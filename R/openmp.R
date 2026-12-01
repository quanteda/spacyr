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
  state <- openmp_state(omp, bundled)
  if (state$status == "ok") return(invisible(FALSE))
  # with torch already imported, both runtimes are in use: nothing to gain
  if (omp$torch_imported()) return(invisible(FALSE))

  fix <- openmp_fix_option()
  if (!(fix == "always" || (fix == "auto" && openmp_env_managed(bundled)))) {
    # a link without its target cannot be loaded, so it ends no session
    if (state$status == "dangling") return(invisible(FALSE))
    stop(openmp_refusal(bundled, state$loaded[1],
                        openmp_link_target(omp, state$loaded[1]), fix),
         call. = FALSE)
  }

  lock <- openmp_lock(bundled)
  on.exit(unlink(lock, recursive = TRUE), add = TRUE)
  # another process may have made the change while this one waited
  state <- openmp_state(omp, bundled)
  if (state$status == "ok") return(invisible(FALSE))

  if (!length(state$loaded)) {
    # a link without its target, and no runtime to link to: torch's own
    if (!openmp_restore(bundled))
      warning("PyTorch's OpenMP runtime, ", bundled, ", is a link to a file ",
              "that no longer exists, and PyTorch's own could not be put back",
              openmp_restore_hint(bundled), call. = FALSE)
    return(invisible(FALSE))
  }

  target <- openmp_link_target(omp, state$loaded[1])
  openmp_link(bundled, target)
  check <- openmp_check_torch(python)
  if (!check$ok) {
    restored <- openmp_restore(bundled)
    stop("PyTorch in this Python environment has its own OpenMP runtime, ",
         "which would end the R session when loaded alongside the one that R ",
         "has loaded (", target, "). spacyr replaced it by a link to R's, but ",
         if (check$timed_out) "a test of PyTorch with it did not finish in time"
         else "PyTorch then failed a test of loading and computing with it",
         ", so spaCy was not loaded.\n",
         if (restored) "PyTorch's own runtime was put back."
         else paste0("PyTorch's own runtime could NOT be put back",
                     openmp_restore_hint(bundled)),
         if (length(check$output))
           paste0("\nThe test ended with:\n  ",
                  paste(check$output, collapse = "\n  ")),
         "\nRemove torch from the environment if no pipeline needs it, or use ",
         "an environment whose torch works with R's OpenMP runtime.",
         call. = FALSE)
  }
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
    "mv ", shQuote(bundled), " ", shQuote(backup), " && ln -s ",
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

# Replace bundled by a link to target, keeping a regular file as the backup
# (a backup from an earlier version of torch is replaced). The link is made
# beside bundled and renamed onto it, so that there is a runtime at that path
# at every moment, and a step that fails leaves torch's own in place.
openmp_link <- function(bundled, target) {
  backup <- openmp_backup(bundled)
  link <- paste0(bundled, ".spacyr-link")
  made_backup <- FALSE
  fail <- function(step) {
    unlink(link)
    # leave the environment as it was found
    if (made_backup && !is_link(bundled) && file.exists(bundled)) unlink(backup)
    stop("PyTorch's OpenMP runtime, ", bundled, ", would end the R session ",
         "when loaded alongside the one that R has loaded, and could not be ",
         "replaced by a link to it (", step, "), so spaCy was not loaded. ",
         "Check that you can write to its directory, or make the change ",
         "yourself:\n  mv ", shQuote(bundled), " ", shQuote(backup),
         " && ln -s ", shQuote(target), " ", shQuote(bundled), call. = FALSE)
  }
  quietly <- function(expr) isTRUE(suppressWarnings(expr))

  if (!is_link(bundled)) {
    if ((file.exists(backup) || is_link(backup)) && !quietly(file.remove(backup)))
      fail("an earlier backup could not be removed")
    made_backup <- quietly(file.link(bundled, backup)) ||
      quietly(file.copy(bundled, backup, copy.date = TRUE))
    if (!made_backup || !file.exists(backup) ||
        !identical(file.size(backup), file.size(bundled)))
      fail("the original could not be kept as a backup")
  }
  unlink(link)
  if (!quietly(file.symlink(target, link))) fail("the link could not be made")
  if (!quietly(file.rename(link, bundled))) fail("the link could not be put in place")
  if (!is_link(bundled) || !file.exists(bundled))
    fail("the link is not in place")
  invisible(TRUE)
}

# Put torch's own runtime back from its backup. Returns whether torch's own
# runtime, a regular file, is in place afterwards.
openmp_restore <- function(bundled) {
  backup <- openmp_backup(bundled)
  # renaming onto the link replaces it in one step
  if (file.exists(backup)) suppressWarnings(file.rename(backup, bundled))
  !is_link(bundled) && file.exists(bundled)
}

# what to do by hand when torch's own runtime could not be put back
openmp_restore_hint <- function(bundled) {
  backup <- openmp_backup(bundled)
  if (file.exists(backup))
    paste0(": it is still at ", backup, ". To put it back yourself:\n  mv ",
           shQuote(backup), " ", shQuote(bundled))
  else paste0(": there is no backup of it at ", backup,
              ". Reinstall torch in the environment to get it back.")
}

# Hold a lock on torch's runtime, a directory beside it, so that R processes
# that start spaCy in the same Python environment at the same time do not
# change the runtime under each other. Waits for another process's lock, and
# takes over one so old that its process must have ended. Returns the lock's
# path, to be removed with unlink(recursive = TRUE).
openmp_lock <- function(bundled, wait = 300, stale = 900) {
  lock <- paste0(bundled, ".spacyr-lock")
  started <- Sys.time()
  seconds_since <- function(time) as.numeric(difftime(Sys.time(), time, units = "secs"))
  repeat {
    if (dir.create(lock, showWarnings = FALSE)) return(lock)
    if (!dir.exists(lock))
      stop("PyTorch's OpenMP runtime, ", bundled, ", would end the R session ",
           "when loaded alongside the one that R has loaded, and its ",
           "directory cannot be written to, so spaCy was not loaded. See the ",
           "section \"OpenMP on macOS\" in ?spacy_initialize.", call. = FALSE)
    age <- seconds_since(file.info(lock)$mtime)
    if (!is.na(age) && age > stale) {
      unlink(lock, recursive = TRUE)
      next
    }
    if (seconds_since(started) > wait)
      stop("Another process has been changing PyTorch's OpenMP runtime for ",
           "more than ", wait, " seconds, so spaCy was not loaded. If no other ",
           "R session is starting spaCy, remove ", lock, " and try again.",
           call. = FALSE)
    Sys.sleep(0.25)
  }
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
