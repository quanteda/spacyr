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
#
# Sessions that use the same environment coordinate through a lock on the
# directory of torch's runtime (see openmp_lock()): a session that changes or
# tests the runtime holds it exclusively, and every other session shares it
# from before it looks at the runtime until torch is loaded, so that the
# runtime it has checked is the one it loads.

# Called by spacy_initialize() on macOS after Python has started and before
# spaCy is imported. Returns, invisibly, whether this session replaced torch's
# runtime by a link. A lock that is still held when it returns is released by
# openmp_release(), which spacy_initialize() calls once spaCy is imported.
resolve_openmp_conflict <- function(python = reticulate::py_config()$python,
                                    wait = 300) {
  openmp_release()
  omp <- load_spacyr_module("spacyr_openmp")
  bundled <- omp$torch_runtime()
  if (is.null(bundled)) return(invisible(FALSE))
  # with torch already imported, its runtime is loaded: nothing to gain
  if (omp$torch_imported()) return(invisible(FALSE))
  fix <- openmp_fix_option()
  allowed <- fix == "always" || (fix == "auto" && openmp_env_managed(bundled))
  # torch's own runtime, and no other loaded in this session: no conflict,
  # also if another session replaces it by a link in the meantime
  if (openmp_untouched(openmp_state(omp, bundled), bundled)) return(invisible(FALSE))

  lock <- NULL
  keep <- FALSE
  on.exit(if (keep) spacyr_env$openmp_lock <- lock else openmp_unlock(lock), add = TRUE)
  linked <- FALSE
  # what this session has itself tested, if anything
  tested <- NULL
  repairs <- 0L
  started <- Sys.time()
  # Look at the runtime under the shared lock. If something has to be changed
  # or tested, do that under the exclusive lock and look again, since other
  # sessions get in while the lock is exchanged. A session that does not get
  # the exclusive lock looks again as well: another may have done the work.
  repeat {
    lock <- openmp_lock(omp, bundled, exclusive = FALSE, wait = wait, lock = lock)
    state <- openmp_state(omp, bundled)
    if (openmp_untouched(state, bundled)) return(invisible(linked))
    if (state$status == "ok" &&
        (openmp_verified(omp, bundled) ||
         (!is.null(tested) && identical(tested[[1]], openmp_fingerprint(omp, bundled))))) {
      keep <- TRUE
      return(invisible(linked))
    }
    if (!allowed) {
      openmp_check_unchanged(omp, bundled, state, fix, python)
      keep <- TRUE
      return(invisible(linked))
    }
    if (repairs >= 3)
      stop("Other R sessions keep changing PyTorch's OpenMP runtime, ", bundled,
           ", so spaCy was not loaded. Sessions of different R installations ",
           "cannot use the same Python environment at the same time.",
           call. = FALSE)
    if (openmp_lock_exclusive(lock)) {
      linked <- openmp_repair(omp, bundled, python) || linked
      repairs <- repairs + 1L
      # as it is now, tested or in no need of a test; the record of the test
      # may not have been written
      tested <- list(openmp_fingerprint(omp, bundled))
    } else {
      if (as.numeric(difftime(Sys.time(), started, units = "secs")) > wait)
        stop("Other processes have been using PyTorch's OpenMP runtime, ",
             bundled, ", for more than ", wait, " seconds while it needs to ",
             "be changed, so spaCy was not loaded. Wait for them to finish ",
             "loading spaCy and try again.", call. = FALSE)
      Sys.sleep(0.1)
    }
  }
}

# Release the lock that resolve_openmp_conflict() left held
openmp_release <- function() {
  lock <- spacyr_env$openmp_lock
  spacyr_env$openmp_lock <- NULL
  openmp_unlock(lock)
}

# torch's own runtime is in place and no other is loaded in this session
openmp_untouched <- function(state, bundled) {
  state$status == "ok" && !is_link(bundled)
}

# In an environment that this session may not change, under a shared lock:
# stop for a conflict, and test a link that has no record of a passed test.
openmp_check_unchanged <- function(omp, bundled, state, fix, python) {
  if (state$status == "dangling")
    stop("PyTorch's OpenMP runtime is a dangling link at ", bundled,
         ". spaCy was not loaded. Reinstall torch, or allow repair with ",
         "options(spacyr.openmp.fix = \"always\").", call. = FALSE)
  if (state$status != "ok")
    stop(openmp_refusal(bundled, state$loaded[1],
                        openmp_link_target(omp, state$loaded[1]), fix),
         call. = FALSE)
  check <- openmp_probe(python)
  if (!isTRUE(check$ok))
    stop(openmp_probe_failure(check, "The environment was left unchanged."),
         call. = FALSE)
  invisible(TRUE)
}

# Under an exclusive lock: bring the runtime to a state in which torch can be
# loaded, test it, and record the passed test. Returns whether torch's
# runtime was replaced by a link; stops if torch cannot be made to work, with
# the runtime put back as it was.
openmp_repair <- function(omp, bundled, python) {
  state <- openmp_state(omp, bundled)
  if (openmp_untouched(state, bundled)) return(FALSE)
  if (state$status == "ok" && openmp_verified(omp, bundled)) return(FALSE)

  if (state$status == "dangling" && !length(state$loaded)) {
    # a link without its target, and no runtime to link to: torch's own
    outcome <- openmp_undo(bundled)
    if (!outcome %in% c("restored", "previous") || !file.exists(bundled))
      stop("PyTorch's OpenMP runtime, ", bundled, ", is a dangling link, ",
           "and PyTorch's own could NOT be put back",
           openmp_restore_hint(bundled), ". spaCy was not loaded.", call. = FALSE)
    return(FALSE)
  }

  repaired <- state$status != "ok"
  rollback <- FALSE
  on.exit(suspendInterrupts({
    if (rollback && openmp_undo(bundled) == "failed")
      warning("PyTorch's own runtime could NOT be put back",
              openmp_restore_hint(bundled), call. = FALSE)
  }), add = TRUE)
  suspendInterrupts({
    # no record of a passed test may outlast a change of what was tested
    if (!openmp_unmark(bundled))
      stop("The record of an earlier test of PyTorch's OpenMP runtime, ",
           openmp_stamp(bundled), ", could not be removed, so spaCy was not ",
           "loaded.", call. = FALSE)
    if (repaired) {
      target <- openmp_link_target(omp, state$loaded[1])
      openmp_link(bundled, target)
      # a link that was there before stays if its test is interrupted: the
      # next session tests it
      rollback <- TRUE
    }
  })
  # an existing link is tested too: its test may never have finished
  check <- openmp_probe(python)
  if (!isTRUE(check$ok)) {
    outcome <- suspendInterrupts(openmp_undo(bundled))
    rollback <- FALSE
    stop(openmp_probe_failure(check, switch(outcome,
      restored = "PyTorch's own runtime was put back.",
      previous = paste0(
        "The link was put back as it was before, since there is no backup ",
        "of PyTorch's own runtime. Reinstall torch in the environment to ",
        "get it back."),
      nothing = paste0(
        "The link was left as it is, since there is no backup of PyTorch's ",
        "own runtime at ", openmp_backup(bundled), ". Reinstall torch in the ",
        "environment to get it back."),
      paste0("PyTorch's own runtime could NOT be put back",
             openmp_restore_hint(bundled)))), call. = FALSE)
  }
  suspendInterrupts({
    rollback <- FALSE
    openmp_forget_previous(bundled)
    openmp_mark_verified(omp, bundled)
  })
  if (repaired)
    message("PyTorch's OpenMP runtime was replaced by a link to the one that R ",
            "uses, since loading both ends the R session ",
            "(see ?spacy_initialize):\n  ", bundled, " -> ", target,
            if (file.exists(openmp_backup(bundled)))
              paste0("\nThe original is kept as ", basename(openmp_backup(bundled)), "."))
  repaired
}

# the test of torch; an error in running it is a failed test
openmp_probe <- function(python) {
  tryCatch(openmp_check_torch(python), error = function(e)
    list(ok = FALSE, timed_out = FALSE, output = conditionMessage(e)))
}

openmp_probe_failure <- function(check, outcome) {
  paste0(
    "PyTorch failed a test of loading and computing with the linked ",
    "OpenMP runtime",
    if (isTRUE(check$timed_out)) " (the test did not finish in time)",
    ", so spaCy was not loaded.\n", outcome,
    if (length(check$output))
      paste0("\nThe test ended with:\n  ", paste(check$output, collapse = "\n  ")),
    "\nRemove torch from the environment if no pipeline needs it, or use ",
    "an environment whose torch works with R's OpenMP runtime.")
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

# torch's own runtime, kept when it is replaced by a link
openmp_backup <- function(bundled) paste0(bundled, ".orig")

# The link that a link replaced, kept until torch has passed its test with
# the new one, when there is no backup of torch's own runtime to go back to
openmp_previous <- function(bundled) paste0(bundled, ".spacyr-previous")

# Stage both the link and a verified backup beside the library, then publish
# each with rename(). Never remove a working runtime to make room for a link.
# On any error or interrupt, restore both the runtime and the previous backup.
#
# A link that has no backup of torch's own runtime beside it, as one made by
# hand, is replaced too. The link it was is kept as openmp_previous(), so that
# it can be put back if torch fails its test with the new one, also by a
# later session if this one ends before the test does.
openmp_link <- function(bundled, target) {
  backup <- openmp_backup(bundled)
  kept <- openmp_previous(bundled)
  stage <- function() tempfile(".spacyr-openmp-", tmpdir = dirname(bundled))
  link <- stage()
  saved <- stage()
  previous <- stage()
  published <- linked <- complete <- made_kept <- FALSE
  had_backup <- file.exists(backup) || is_link(backup)
  was_link <- is_link(bundled)
  old_target <- if (was_link) Sys.readlink(bundled) else NULL
  quietly <- function(expr) isTRUE(suppressWarnings(expr))
  # failures of writing say so; the others say what is in the way
  fail <- function(step, writing = TRUE)
    stop("PyTorch's OpenMP runtime, ", bundled, ", could not be replaced ",
         "by a link (", step, "), so spaCy was not loaded. ",
         if (writing) "Check that you can write to its directory. ",
         "See the section \"OpenMP on macOS\" in ?spacy_initialize.",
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
      # the link kept by this call is not needed once the link is as it was
      if (made_kept && restored && !quietly(file.remove(kept)))
        warning("Could not remove ", kept, call. = FALSE)
    }
    # Keep recovery material if rollback failed.
    for (path in c(link, saved, if (complete || (restored && backup_restored)) previous)) {
      if ((file.exists(path) || is_link(path)) && !quietly(file.remove(path)))
        warning("Could not remove temporary OpenMP file ", path, call. = FALSE)
    }
  }), add = TRUE)

  if (!utils::file_test("-f", target))
    fail("the target is not a regular file", writing = FALSE)
  if (had_backup && (is_link(backup) || !utils::file_test("-f", backup)))
    fail("the backup is not a regular file", writing = FALSE)
  if (!was_link && !utils::file_test("-f", bundled))
    fail("the original is not a regular file", writing = FALSE)
  if (!quietly(file.symlink(target, link))) fail("the link could not be made")
  if (!was_link) {
    if (!copy_backup(bundled, saved)) fail("the original could not be backed up")
    if (had_backup && !copy_backup(backup, previous))
      fail("the previous backup could not be preserved")
    suspendInterrupts({
      if (!quietly(file.rename(saved, backup))) fail("the backup could not be put in place")
      published <- TRUE
    })
  } else if (!had_backup && !is_link(kept)) {
    # a link kept by an earlier change whose test never finished stays: it
    # is the last state in which the link was not being changed
    if (file.exists(kept)) fail("a file is in the way of keeping the link", writing = FALSE)
    suspendInterrupts({
      if (!quietly(file.symlink(old_target, saved)) || !quietly(file.rename(saved, kept)))
        fail("the link could not be kept")
      made_kept <- TRUE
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

# Take back a link whose test torch did not pass, or never finished. With a
# backup of torch's own runtime, that is put back ("restored"); without one,
# the link that was replaced is ("previous"), or else there is nothing to go
# back to and the link stays ("nothing"). "failed" if a step did not work.
# The record of a passed test is removed first.
openmp_undo <- function(bundled) {
  backup <- openmp_backup(bundled)
  kept <- openmp_previous(bundled)
  quietly <- function(expr) isTRUE(suppressWarnings(expr))
  openmp_unmark(bundled)
  outcome <- if (file.exists(backup) || is_link(backup)) {
    if (openmp_restore(bundled)) "restored" else "failed"
  } else if (!is_link(bundled)) {
    if (utils::file_test("-f", bundled)) "restored" else "failed"
  } else if (is_link(kept)) {
    if (quietly(file.rename(kept, bundled))) "previous" else "failed"
  } else "nothing"
  if (outcome == "restored") openmp_forget_previous(bundled)
  outcome
}

# the link that was replaced is not needed once torch works without it
openmp_forget_previous <- function(bundled) {
  kept <- openmp_previous(bundled)
  if (is_link(kept)) suppressWarnings(file.remove(kept))
  invisible(!is_link(kept))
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

# The record of a passed test: a file beside the runtime that holds what the
# test vouches for, as the Python module describes it (the link, the runtime
# it gives, torch's own runtime and torch's libraries). A link is taken as
# tested only while all of that is as recorded. The record is written after
# the test has passed and removed before anything it describes is changed, in
# both cases under the exclusive lock, so that a test that did not finish
# leaves none.
openmp_stamp <- function(bundled) paste0(bundled, ".spacyr-verified")

openmp_fingerprint <- function(omp, bundled) {
  described <- tryCatch(omp$fingerprint(bundled), error = function(e) NULL)
  if (is.null(described)) NULL else as.character(unlist(described))
}

openmp_verified <- function(omp, bundled) {
  stamp <- openmp_stamp(bundled)
  if (is_link(stamp) || !utils::file_test("-f", stamp)) return(FALSE)
  recorded <- tryCatch(suppressWarnings(readLines(stamp, warn = FALSE, encoding = "UTF-8")),
                       error = function(e) NULL)
  current <- openmp_fingerprint(omp, bundled)
  length(current) > 0 && identical(enc2utf8(recorded), enc2utf8(current))
}

# Record a passed test. Without the record, the next session tests again, so
# failing to write it is not an error.
openmp_mark_verified <- function(omp, bundled) {
  current <- openmp_fingerprint(omp, bundled)
  if (!length(current)) return(invisible(FALSE))
  staged <- tempfile(".spacyr-openmp-", tmpdir = dirname(bundled))
  written <- tryCatch(suppressWarnings({
    writeLines(enc2utf8(current), staged, useBytes = TRUE)
    file.rename(staged, openmp_stamp(bundled))
  }), error = function(e) FALSE)
  if (!isTRUE(written)) suppressWarnings(file.remove(staged))
  invisible(isTRUE(written))
}

# Remove the record; whether there is none afterwards
openmp_unmark <- function(bundled) {
  stamp <- openmp_stamp(bundled)
  if (file.exists(stamp) || is_link(stamp)) suppressWarnings(file.remove(stamp))
  !(file.exists(stamp) || is_link(stamp))
}

# Lock the directory of torch's runtime, shared or exclusive, through the
# Python module (flock()). The directory is locked, and not a file in it,
# because every session that can load torch can open it, also where it cannot
# write: a user of an environment that another user or an administrator
# installed still shares the lock with whoever changes it. The operating
# system releases the lock when its process ends, so a lock is never taken
# over because of its age. Given a lock, converts it; other sessions may get
# in between, so the runtime has to be looked at again afterwards. Waits for
# other sessions, and stops when the wait is over. To exchange a shared lock
# for the exclusive one, see openmp_lock_exclusive().
openmp_lock <- function(omp, bundled, exclusive, wait = 300, lock = NULL) {
  directory <- dirname(bundled)
  cannot <- function(e) {
    openmp_unlock(lock)
    stop("The directory of PyTorch's OpenMP runtime, ", directory, ", cannot ",
         "be locked (", conditionMessage(e), "), so spaCy was not loaded: ",
         "without the lock, another R session could change the runtime ",
         "while this one loads it.", call. = FALSE)
  }
  if (is.null(lock))
    lock <- list(omp = omp, fd = tryCatch(omp$lock_open(directory), error = cannot))
  started <- Sys.time()
  repeat {
    if (isTRUE(tryCatch(lock$omp$lock_try(lock$fd, exclusive), error = cannot)))
      return(lock)
    if (as.numeric(difftime(Sys.time(), started, units = "secs")) > wait) {
      openmp_unlock(lock)
      stop("Another process has been changing PyTorch's OpenMP runtime for ",
           "more than ", wait, " seconds, so spaCy was not loaded. Wait for ",
           "that process to finish and try again.", call. = FALSE)
    }
    Sys.sleep(0.1)
  }
}

# Exchange a shared lock for the exclusive one, without waiting; whether it
# was obtained. The share is given up first, and is lost either way: sessions
# that all kept their share while asking for the exclusive lock would wait
# for each other without end. The runtime has to be looked at again after.
openmp_lock_exclusive <- function(lock) {
  tryCatch({
    lock$omp$lock_unlock(lock$fd)
    isTRUE(lock$omp$lock_try(lock$fd, TRUE))
  }, error = function(e) {
    openmp_unlock(lock)
    stop("The directory of PyTorch's OpenMP runtime cannot be locked (",
         conditionMessage(e), "), so spaCy was not loaded.", call. = FALSE)
  })
}

openmp_unlock <- function(lock) {
  if (!is.null(lock)) try(lock$omp$lock_close(lock$fd), silent = TRUE)
  invisible(NULL)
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
