# OpenMP on macOS (#325). R for macOS has its own copy of the OpenMP runtime
# (libomp.dylib), which packages such as data.table load, and PyTorch's wheels
# bundle another. A process that loads both is aborted by the second
# ("OMP: Error #15"), which ends the R session; spaCy imports torch whenever
# it is installed, so this happens in spacy_initialize() for any model once a
# transformer pipeline has been installed. Allowing the duplicate
# (KMP_DUPLICATE_LIB_OK) is no remedy: the two copies share symbols, and the
# process crashes when torch's threads start. The remedy is a single runtime:
# torch's copy is replaced by a link to the one that is loaded, which is then
# the only one in the process.
#
# That changes files of the Python environment, so it is done without being
# asked only in the virtual environment that spacyr manages; see
# openmp_fix_option(). Whenever the conflict cannot be removed,
# spacy_initialize() stops with an error before spaCy is imported: an error
# can be dealt with, and the end of the R session cannot.

# Called by spacy_initialize() on macOS after Python has started and before
# spaCy is imported. Returns, invisibly, whether torch's runtime was linked.
resolve_openmp_conflict <- function(python = reticulate::py_config()$python) {
  omp <- load_spacyr_module("spacyr_openmp")
  bundled <- omp$torch_runtime()
  if (is.null(bundled)) return(invisible(FALSE))
  # An existing link may belong to a repair whose probe is still running.
  # Wait for its owner before accepting it, even if it currently looks safe.
  if (omp$torch_imported()) return(invisible(FALSE))
  fix <- openmp_fix_option()
  allowed <- fix == "always" || (fix == "auto" && openmp_env_managed(bundled))
  state <- openmp_state(omp, bundled)
  if (file.exists(openmp_lock_path(bundled)) ||
      (allowed && (state$status != "ok" || is_link(bundled)))) {
    lock <- openmp_lock(bundled)
    on.exit(filelock::unlock(lock), add = TRUE)
    state <- openmp_state(omp, bundled)
  }
  if (state$status == "ok" && !is_link(bundled)) return(invisible(FALSE))

  if (state$status != "ok" && !allowed) {
    if (state$status == "dangling")
      stop("PyTorch's OpenMP runtime is a dangling link at ", bundled,
           ". spaCy was not loaded. Reinstall torch, or allow repair with ",
           "options(spacyr.openmp.fix = \"always\").", call. = FALSE)
    stop(openmp_refusal(bundled, state$loaded[1],
                        openmp_link_target(omp, state$loaded[1]), fix),
         call. = FALSE)
  }

  if (state$status == "dangling" && !length(state$loaded)) {
    if (!openmp_restore(bundled))
      stop("PyTorch's OpenMP runtime, ", bundled, ", is a dangling link, ",
           "and PyTorch's own could NOT be put back",
           openmp_restore_hint(bundled), ". spaCy was not loaded.", call. = FALSE)
    return(invisible(FALSE))
  }

  repaired <- state$status != "ok"
  rollback <- FALSE
  on.exit(suspendInterrupts({
    if (rollback && !openmp_restore(bundled))
      warning("PyTorch's own runtime could NOT be put back",
              openmp_restore_hint(bundled), call. = FALSE)
  }), add = TRUE, after = FALSE)
  if (repaired) {
    target <- openmp_link_target(omp, state$loaded[1])
    suspendInterrupts({
      openmp_link(bundled, target)
      rollback <- TRUE
    })
  }
  # Recheck existing links too: a previous owner may have died during its
  # probe, or R's runtime may have changed since a successful earlier probe.
  check <- tryCatch(openmp_check_torch(python), error = function(e)
    list(ok = FALSE, timed_out = FALSE, output = conditionMessage(e)))
  if (!isTRUE(check$ok)) {
    restored <- allowed && openmp_restore(bundled)
    rollback <- FALSE
    stop("PyTorch failed a test of loading and computing with the linked ",
         "OpenMP runtime",
         if (isTRUE(check$timed_out)) " (the test did not finish in time)",
         ", so spaCy was not loaded.\n",
         if (restored) "PyTorch's own runtime was put back."
         else if (!allowed) "The environment was left unchanged."
         else paste0("PyTorch's own runtime could NOT be put back",
                     openmp_restore_hint(bundled)),
         if (length(check$output))
           paste0("\nThe test ended with:\n  ",
                  paste(check$output, collapse = "\n  ")),
         "\nRemove torch from the environment if no pipeline needs it, or use ",
         "an environment whose torch works with R's OpenMP runtime.",
         call. = FALSE)
  }
  rollback <- FALSE
  if (!repaired) return(invisible(FALSE))
  message("PyTorch's OpenMP runtime was replaced by a link to the one that R ",
          "uses, since loading both ends the R session ",
          "(see ?spacy_initialize):\n  ", bundled, " -> ", target,
          "\nThe original is kept as ", basename(openmp_backup(bundled)), ".")
  invisible(TRUE)
}

# The option spacyr.openmp.fix says where torch's runtime may be replaced:
# "auto" (the default) only in the virtual environment that spacyr manages,
# "always" in any Python environment, and "never" in none.
openmp_fix_option <- function() {
  fix <- getOption("spacyr.openmp.fix", "auto")
  if (!is.character(fix) || length(fix) != 1 || is.na(fix) ||
      !fix %in% c("auto", "always", "never"))
    stop("The option spacyr.openmp.fix must be \"auto\", \"always\" or \"never\"",
         call. = FALSE)
  fix
}

# The directory of the virtual environment that spacyr manages, which
# spacy_install() creates and spacy_uninstall() removes: the one named by
# SPACY_PYTHON, "r-spacyr" by default. NULL if there is none, or if another
# Python was chosen with RETICULATE_PYTHON.
managed_env_dir <- function() {
  if (nzchar(Sys.getenv("RETICULATE_PYTHON"))) return(NULL)
  envname <- Sys.getenv("SPACY_PYTHON", unset = "r-spacyr")
  if (!reticulate::virtualenv_exists(envname)) return(NULL)
  # the interpreter is in bin/ inside the environment
  dirname(dirname(reticulate::virtualenv_python(envname)))
}

# whether torch's runtime is a file of the environment that spacyr manages
openmp_env_managed <- function(bundled) {
  env <- managed_env_dir()
  if (is.null(env)) return(FALSE)
  env <- normalizePath(env, mustWork = FALSE)
  startsWith(normalizePath(dirname(bundled), mustWork = FALSE), paste0(env, "/"))
}

# The error for a conflict that spacyr may not remove
openmp_refusal <- function(bundled, loaded, target, fix) {
  backup <- openmp_backup(bundled)
  paste0(
    "PyTorch in this Python environment has its own OpenMP runtime (", bundled,
    "), and R has already loaded another (", loaded, "). Loading both would ",
    "end the R session, so spaCy was not loaded.\n",
    "spacyr can replace PyTorch's copy by a link to R's, keeping the original ",
    "as ", basename(backup), ", but ",
    if (fix == "never")
      "options(spacyr.openmp.fix = \"never\") is set, so nothing was changed. "
    else paste0(
      "it does not change a Python environment that it does not manage ",
      "unless you allow it. "),
    "To allow it, set options(spacyr.openmp.fix = \"always\") and call ",
    "spacy_initialize() again. To make the change yourself:\n  ",
    "test ! -e ", shQuote(backup), " && test ! -L ", shQuote(backup),
    " && mv ", shQuote(bundled), " ", shQuote(backup), " && ln -s ",
    shQuote(target), " ", shQuote(bundled), "\n",
    "PyTorch then uses R's runtime also outside R. See the section ",
    "\"OpenMP on macOS\" in ?spacy_initialize.")
}

# Which runtimes other than torch's are loaded, and whether there is a
# conflict to remove ("conflict"), torch's is a link without its target
# ("dangling"), or neither ("ok").
openmp_state <- function(omp, bundled) {
  loaded <- as.character(unlist(omp$loaded_runtimes()))
  same <- vapply(loaded, function(path) isTRUE(omp$same_file(path, bundled)),
                 logical(1))
  others <- loaded[!same]
  status <- if (is_link(bundled) && !file.exists(bundled)) "dangling"
            else if (length(others)) "conflict" else "ok"
  list(status = status, loaded = others)
}

# The path to link to: R's own runtime by the path that does not name R's
# version, so that the link survives an update of R, or else the runtime as
# it was loaded.
openmp_link_target <- function(omp, loaded,
                               r_runtime = file.path(R.home("lib"), "libomp.dylib")) {
  if (isTRUE(omp$same_file(loaded, r_runtime))) r_runtime else loaded
}

openmp_backup <- function(bundled) paste0(bundled, ".orig")

# Stage both the link and a verified backup beside the library, then publish
# each with rename(). Never remove a working runtime to make room for a link.
# On any error or interrupt, restore both the runtime and the previous backup.
openmp_link <- function(bundled, target) {
  backup <- openmp_backup(bundled)
  stage <- function() tempfile(".spacyr-openmp-", tmpdir = dirname(bundled))
  link <- stage()
  saved <- stage()
  previous <- stage()
  published <- linked <- complete <- FALSE
  had_backup <- file.exists(backup) || is_link(backup)
  was_link <- is_link(bundled)
  old_target <- if (was_link) Sys.readlink(bundled) else NULL
  quietly <- function(expr) isTRUE(suppressWarnings(expr))
  fail <- function(step)
    stop("PyTorch's OpenMP runtime, ", bundled, ", could not be replaced ",
         "by a link (", step, "), so spaCy was not loaded. ",
         "Check that you can write to its directory. See ?spacy_initialize.",
         call. = FALSE)
  copy_backup <- function(from, to) {
    made <- quietly(file.link(from, to)) ||
      quietly(file.copy(from, to, copy.date = TRUE))
    made && utils::file_test("-f", to) && !is_link(to) &&
      !is.na(tools::md5sum(to)) &&
      identical(unname(tools::md5sum(from)), unname(tools::md5sum(to)))
  }
  on.exit(suspendInterrupts({
    restored <- backup_restored <- TRUE
    if (!complete) {
      if (linked) {
        restored <- if (was_link) {
          quietly(file.symlink(old_target, link)) && quietly(file.rename(link, bundled))
        } else openmp_restore(bundled)
        if (!restored)
          warning("PyTorch's own runtime could NOT be put back",
                  openmp_restore_hint(bundled), call. = FALSE)
      }
      if (published && restored) {
        undone <- if (had_backup) quietly(file.rename(previous, backup))
                  else !file.exists(backup) || quietly(file.remove(backup))
        backup_restored <- undone
        if (!undone)
          warning("Could not restore the previous OpenMP backup; check ", backup,
                  " and ", previous, call. = FALSE)
      }
    }
    # Keep recovery material if rollback failed.
    for (path in c(link, saved, if (complete || (restored && backup_restored)) previous)) {
      if ((file.exists(path) || is_link(path)) && !quietly(file.remove(path)))
        warning("Could not remove temporary OpenMP file ", path, call. = FALSE)
    }
  }), add = TRUE)

  if (!utils::file_test("-f", target)) fail("the target is not a regular file")
  if (had_backup && (is_link(backup) || !utils::file_test("-f", backup)))
    fail("the backup is not a regular file")
  if (was_link) {
    if (!had_backup) fail("there is no original runtime backup")
  } else if (!utils::file_test("-f", bundled)) fail("the original is not a regular file")
  if (!quietly(file.symlink(target, link))) fail("the link could not be made")
  if (!was_link) {
    if (!copy_backup(bundled, saved)) fail("the original could not be backed up")
    if (had_backup && !copy_backup(backup, previous))
      fail("the previous backup could not be preserved")
    suspendInterrupts({
      if (!quietly(file.rename(saved, backup))) fail("the backup could not be put in place")
      published <- TRUE
    })
  }
  suspendInterrupts({
    if (!quietly(file.rename(link, bundled))) fail("the link could not be put in place")
    linked <- TRUE
  })
  if (!is_link(bundled) || !utils::file_test("-f", bundled)) fail("the link is not in place")
  complete <- TRUE
  invisible(TRUE)
}

# Restore only a regular backup. A symlink or directory must never be renamed
# over the runtime, and a failed rename must not be reported as success.
openmp_restore <- function(bundled) {
  backup <- openmp_backup(bundled)
  tryCatch({
    if (file.exists(backup) || is_link(backup)) {
      if (is_link(backup) || !utils::file_test("-f", backup)) return(FALSE)
      digest <- unname(tools::md5sum(backup))
      if (is.na(digest) || !isTRUE(suppressWarnings(file.rename(backup, bundled))))
        return(FALSE)
      return(!is_link(bundled) && utils::file_test("-f", bundled) &&
               identical(unname(tools::md5sum(bundled)), digest))
    }
    !is_link(bundled) && utils::file_test("-f", bundled)
  }, error = function(e) FALSE)
}

# what to do by hand when torch's own runtime could not be put back
openmp_restore_hint <- function(bundled) {
  backup <- openmp_backup(bundled)
  if (!is_link(backup) && utils::file_test("-f", backup))
    paste0(": it is still at ", backup, ". To put it back yourself:\n  mv ",
           shQuote(backup), " ", shQuote(bundled))
  else paste0(": there is no usable regular backup of it at ", backup,
              ". Reinstall torch in the environment to get it back.")
}

openmp_lock_path <- function(bundled) paste0(bundled, ".spacyr-lock")

# OS locks are released when a process exits, including after a crash. Keep
# the lock file: unlinking it can let two processes lock different inodes at
# the same path. Never steal a lock merely because its owner has been slow.
openmp_lock <- function(bundled, wait = 300) {
  lock <- tryCatch(filelock::lock(openmp_lock_path(bundled), timeout = wait * 1000),
                   error = function(e)
    stop("PyTorch's OpenMP runtime directory cannot be written to or locked: ",
         conditionMessage(e), ". spaCy was not loaded.", call. = FALSE))
  if (is.null(lock))
    stop("Another process has been changing PyTorch's OpenMP runtime for ",
         "more than ", wait, " seconds, so spaCy was not loaded. ",
         "Wait for that process to finish and try again; do not remove ",
         openmp_lock_path(bundled), ".", call. = FALSE)
  lock
}

# Whether torch works with the runtime now in place: in a process of its own,
# import it and compute with two threads, which starts the runtime's threads.
# The working directory is not searched for modules. Returns whether the test
# passed, whether it ran out of time, and the end of its output.
openmp_check_torch <- function(python, timeout = 180) {
  code <- paste(c(
    "import sys",
    "sys.path[:] = [p for p in sys.path if p]",
    "import torch",
    "torch.set_num_threads(2)",
    "x = torch.ones((512, 512))",
    "y = torch.mm(x, x)",
    "assert y.sum().item() == 512 ** 3",
    "z = torch.ones(1000000).mul(2).sum().item()",
    "assert z == 2000000"), collapse = "; ")
  # a Python that cannot be run is a failed test, not an error here
  out <- tryCatch(
    suppressWarnings(system2(python, c("-c", shQuote(code)),
                             stdout = TRUE, stderr = TRUE, timeout = timeout)),
    error = function(e) structure(conditionMessage(e), status = 127L))
  status <- attr(out, "status")
  status <- if (is.null(status)) 0L else as.integer(status)
  list(ok = identical(status, 0L), timed_out = identical(status, 124L),
       output = if (identical(status, 0L)) character() else utils::tail(out, 5))
}

is_link <- function(path) {
  link <- Sys.readlink(path)
  !is.na(link) & nzchar(link)
}
