context("OpenMP runtimes on macOS")

# Most of these tests need no Python: the functions of the Python module, the
# test of torch in a process of its own, and whether spacyr manages the
# environment are replaced. The last tests use the real environment.

# a directory standing for torch's lib, and a runtime standing for R's
# (in R's temporary directory, which is removed with the session)
openmp_fixture <- function() {
  dir <- tempfile("openmp")
  dir.create(file.path(dir, "torch", "lib"), recursive = TRUE)
  dir.create(file.path(dir, "R"))
  bundled <- file.path(dir, "torch", "lib", "libomp.dylib")
  loaded <- file.path(dir, "R", "libomp.dylib")
  writeLines("torch's runtime", bundled)
  writeLines("R's runtime", loaded)
  writeLines("torch's library", file.path(dir, "torch", "lib", "libtorch_cpu.dylib"))
  list(bundled = bundled, loaded = loaded, backup = paste0(bundled, ".orig"),
       stamp = paste0(bundled, ".spacyr-verified"),
       previous = paste0(bundled, ".spacyr-previous"),
       library = file.path(dir, "torch", "lib", "libtorch_cpu.dylib"))
}

# the same file, following links, standing for os.path.samefile() in Python
same_path <- function(a, b) {
  file.exists(a) && file.exists(b) && normalizePath(a) == normalizePath(b)
}

# standing for fingerprint() in Python: the link, the runtime it gives,
# torch's own runtime and torch's libraries, here by their contents
fake_fingerprint <- function(bundled) {
  if (!file.exists(bundled)) return(NULL)
  libraries <- sort(list.files(dirname(bundled), pattern = "\\.dylib$", full.names = TRUE))
  libraries <- libraries[!startsWith(basename(libraries), basename(bundled))]
  backup <- paste0(bundled, ".orig")
  digest <- function(path) unname(tools::md5sum(path))
  as.list(c("test", paste("link", Sys.readlink(bundled)),
            paste("runtime", normalizePath(bundled), digest(bundled)),
            paste("original", if (file.exists(backup)) digest(backup) else ""),
            paste("torch", basename(libraries), digest(libraries))))
}

# What the sessions under test did with the lock: "open", "shared", "unlock",
# "exclusive" and "close", and whether torch's runtime was a link at "close"
lock_log <- new.env()

mock_module <- function(bundled, loaded, torch_imported = FALSE) {
  lock_log$events <- character()
  lock_log$link_at_close <- NA
  record <- function(event) lock_log$events <- c(lock_log$events, event)
  list(torch_runtime = function() bundled,
       loaded_runtimes = function() as.list(loaded),
       same_file = same_path,
       fingerprint = fake_fingerprint,
       lock_open = function(directory) { record("open"); 1L },
       lock_try = function(fd, exclusive) {
         record(if (exclusive) "exclusive" else "shared")
         TRUE
       },
       lock_unlock = function(fd) { record("unlock"); NULL },
       lock_close = function(fd) {
         record("close")
         lock_log$link_at_close <- !is.null(bundled) && spacyr:::is_link(bundled)
         NULL
       },
       torch_imported = function() torch_imported)
}

passes <- function(python, ...) list(ok = TRUE, timed_out = FALSE, output = character())
fails <- function(python, ...) list(ok = FALSE, timed_out = FALSE, output = "ImportError: no")

# a test of torch that passes, and counts how often it is run
probes <- new.env()
counted <- function(python, ...) {
  probes$n <- probes$n + 1L
  passes(python, ...)
}

mock_openmp <- function(bundled, loaded, torch_imported = FALSE, check = passes,
                        managed = TRUE, module = mock_module(bundled, loaded, torch_imported),
                        env = parent.frame()) {
  probes$n <- 0L
  # a lock that the test leaves held is released before the mock is undone
  do.call(on.exit, list(quote(spacyr:::openmp_release()), add = TRUE, after = FALSE),
          envir = env)
  local_mocked_bindings(load_spacyr_module = function(name) module,
                        openmp_check_torch = check,
                        openmp_env_managed = function(bundled) managed,
                        .package = "spacyr", .env = env)
}

# set the option for the rest of a test; NULL is the default, "auto"
local_fix <- function(fix, env = parent.frame()) {
  old <- options(spacyr.openmp.fix = fix)
  # run before the handlers added earlier, so that the first value comes back
  do.call(on.exit, list(substitute(options(old), list(old = old)),
                        add = TRUE, after = FALSE), envir = env)
}

# torch's own runtime, and nothing that spacyr keeps beside it
untouched <- function(f) {
  !spacyr:::is_link(f$bundled) &&
    identical(readLines(f$bundled), "torch's runtime") &&
    !file.exists(f$backup) && !file.exists(f$stamp) && !spacyr:::is_link(f$previous)
}

# no file that is only there while the runtime is being replaced
no_staging <- function(f) {
  !length(list.files(dirname(f$bundled), pattern = "^\\.spacyr-openmp-", all.files = TRUE))
}

skip_without_links <- function() {
  skip_on_os("windows")
}

test_that("torch's runtime is replaced by a link to the one that is loaded", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  mock_openmp(f$bundled, f$loaded, check = counted)
  expect_message(linked <- spacyr:::resolve_openmp_conflict("python"),
                 "replaced by a link")
  expect_true(linked)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$bundled), "R's runtime")
  expect_identical(readLines(f$backup), "torch's runtime")
  expect_true(no_staging(f))
  expect_identical(probes$n, 1L)
  # changed and tested under the exclusive lock, for which the share is
  # given up first; it is then shared again and held for spacy_initialize()
  # to release once torch is loaded
  expect_identical(lock_log$events, c("open", "shared", "unlock", "exclusive", "shared"))
  expect_false(is.null(spacyr:::spacyr_env$openmp_lock))
  spacyr:::openmp_release()
  expect_identical(lock_log$events,
                   c("open", "shared", "unlock", "exclusive", "shared", "close"))
  expect_null(spacyr:::spacyr_env$openmp_lock)
  # nothing but the backup and the record of the test is left beside it
  expect_setequal(list.files(dirname(f$bundled), all.files = TRUE, no.. = TRUE),
                  c(basename(f$bundled), basename(f$backup), basename(f$stamp),
                    basename(f$library)))

  # once linked and tested, there is nothing more to do: no test, and no
  # exclusive lock that other sessions would have to wait for
  mock_openmp(f$bundled, f$loaded,
              check = function(...) stop("torch must not be tested again"))
  expect_silent(linked <- spacyr:::resolve_openmp_conflict("python"))
  expect_false(linked)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(lock_log$events, c("open", "shared"))
})

test_that("nothing is changed without two runtimes", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  # torch is not installed, or has no runtime of its own
  mock_openmp(NULL, f$loaded)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  # no runtime is loaded
  mock_openmp(f$bundled, character())
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  # only torch's own is loaded
  mock_openmp(f$bundled, f$bundled)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  # torch is already imported
  mock_openmp(f$bundled, f$loaded, torch_imported = TRUE)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_true(untouched(f))
})

test_that("an environment that spacyr does not manage is changed only when allowed", {
  skip_without_links()
  f <- openmp_fixture()
  mock_openmp(f$bundled, f$loaded, managed = FALSE)

  # by default, the conflict is an error and no file is changed
  local_fix(NULL)
  err <- expect_error(spacyr:::resolve_openmp_conflict("python"),
                      "does not change a Python environment that it does not manage")
  expect_match(conditionMessage(err), "spacyr.openmp.fix = \"always\"", fixed = TRUE)
  # the change to make by hand keeps the original
  expect_match(conditionMessage(err),
               paste0("mv '", f$bundled, "' '", f$backup, "' && ln -s "), fixed = TRUE)
  expect_false(grepl("ln -sf", conditionMessage(err), fixed = TRUE))
  expect_true(untouched(f))

  local_fix("auto")
  expect_error(spacyr:::resolve_openmp_conflict("python"), "does not manage")
  expect_true(untouched(f))

  local_fix("always")
  expect_message(spacyr:::resolve_openmp_conflict("python"), "replaced by a link")
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")
})

test_that("the option can forbid the change, and is checked", {
  skip_without_links()
  f <- openmp_fixture()
  before <- getOption("spacyr.openmp.fix")
  mock_openmp(f$bundled, f$loaded, managed = TRUE)
  local_fix("never")
  expect_error(spacyr:::resolve_openmp_conflict("python"),
               "spacyr.openmp.fix = \"never\"\\) is set, so nothing was changed")
  expect_true(untouched(f))

  for (bad in list("sometimes", TRUE, c("auto", "always"), NA_character_)) {
    local_fix(bad)
    expect_error(spacyr:::resolve_openmp_conflict("python"),
                 "must be \"auto\", \"always\" or \"never\"")
  }
  expect_true(untouched(f))
  # (checked by the next test: the option is as it was after this one)
  assign("openmp_option_before", list(before), envir = globalenv())
})

test_that("the tests leave the option as it was", {
  before <- get0("openmp_option_before", envir = globalenv())
  skip_if(is.null(before), "the previous test did not run")
  rm("openmp_option_before", envir = globalenv())
  expect_identical(getOption("spacyr.openmp.fix"), before[[1]])
})

test_that("only the environment that spacyr manages counts as managed", {
  skip_without_links()
  f <- openmp_fixture()
  env <- dirname(dirname(dirname(f$bundled)))
  local_mocked_bindings(managed_env_dir = function() env, .package = "spacyr")
  expect_true(spacyr:::openmp_env_managed(f$bundled))
  # a file of another environment, even one whose path starts the same
  other <- paste0(env, "-other")
  dir.create(file.path(other, "torch", "lib"), recursive = TRUE)
  expect_false(spacyr:::openmp_env_managed(file.path(other, "torch", "lib", "libomp.dylib")))
  local_mocked_bindings(managed_env_dir = function() NULL, .package = "spacyr")
  expect_false(spacyr:::openmp_env_managed(f$bundled))
})

test_that("a Python chosen with RETICULATE_PYTHON is not managed", {
  old <- Sys.getenv("RETICULATE_PYTHON", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RETICULATE_PYTHON")
          else Sys.setenv(RETICULATE_PYTHON = old), add = TRUE)
  Sys.setenv(RETICULATE_PYTHON = "/somewhere/else/bin/python")
  expect_null(spacyr:::managed_env_dir())
})

test_that("a runtime that came back with a new torch is linked again", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  writeLines("an earlier torch's runtime", f$backup)
  mock_openmp(f$bundled, f$loaded)
  expect_message(spacyr:::resolve_openmp_conflict("python"), "replaced by a link")
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")
})

test_that("a link without its target is linked again, or torch's own put back", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  gone <- file.path(dirname(f$loaded), "gone", "libomp.dylib")
  file.rename(f$bundled, f$backup)
  file.symlink(gone, f$bundled)
  expect_false(file.exists(f$bundled))
  mock_openmp(f$bundled, f$loaded)
  expect_message(spacyr:::resolve_openmp_conflict("python"), "replaced by a link")
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")

  # with no runtime loaded, torch gets its own back
  file.remove(f$bundled)
  file.symlink(gone, f$bundled)
  mock_openmp(f$bundled, character())
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_true(untouched(f))

  # A broken external environment is left alone and initialization stops.
  file.rename(f$bundled, f$backup)
  file.symlink(gone, f$bundled)
  mock_openmp(f$bundled, f$loaded, managed = FALSE)
  expect_error(spacyr:::resolve_openmp_conflict("python"), "dangling link")
  expect_identical(Sys.readlink(f$bundled), gone)
  expect_identical(readLines(f$backup), "torch's runtime")
})

test_that("a failed test of torch is an error, with torch's runtime put back", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  # whether or not torch would work with its own runtime: it may load that
  # runtime and then fail, which in R would already have ended the session
  mock_openmp(f$bundled, f$loaded, check = fails)
  err <- expect_error(spacyr:::resolve_openmp_conflict("python"),
                      "failed a test of loading and computing with")
  expect_match(conditionMessage(err), "PyTorch's own runtime was put back", fixed = TRUE)
  expect_match(conditionMessage(err), "ImportError: no", fixed = TRUE)
  expect_true(untouched(f))

  mock_openmp(f$bundled, f$loaded,
              check = function(python, ...) list(ok = FALSE, timed_out = TRUE,
                                                 output = character()))
  expect_error(spacyr:::resolve_openmp_conflict("python"), "did not finish in time")
  expect_true(untouched(f))
})

test_that("a runtime that could not be put back is reported", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  mock_openmp(f$bundled, f$loaded, check = fails)
  local_mocked_bindings(openmp_restore = function(bundled) FALSE, .package = "spacyr")
  err <- expect_error(spacyr:::resolve_openmp_conflict("python"),
                      "could NOT be put back")
  # with the command that puts it back
  expect_match(conditionMessage(err),
               paste0("mv '", f$backup, "' '", f$bundled, "'"), fixed = TRUE)
  # the lock is released, not left for spacy_initialize()
  expect_identical(utils::tail(lock_log$events, 1), "close")
  expect_null(spacyr:::spacyr_env$openmp_lock)
})

test_that("putting the runtime back says whether torch's own is in place", {
  skip_without_links()
  f <- openmp_fixture()
  # nothing to put back, and torch's own is there
  expect_true(spacyr:::openmp_restore(f$bundled))
  spacyr:::openmp_link(f$bundled, f$loaded)
  expect_true(spacyr:::is_link(f$bundled))
  expect_true(spacyr:::openmp_restore(f$bundled))
  expect_true(untouched(f))
  # a link and no backup
  spacyr:::openmp_link(f$bundled, f$loaded)
  file.remove(f$backup)
  expect_false(spacyr:::openmp_restore(f$bundled))
  expect_match(spacyr:::openmp_restore_hint(f$bundled), "Reinstall torch")
})

test_that("a runtime that cannot be replaced is an error, and is left as it was", {
  skip_without_links()
  skip_on_cran()
  f <- openmp_fixture()
  local_fix(NULL)
  mock_openmp(f$bundled, f$loaded)
  Sys.chmod(dirname(f$bundled), "0555")
  # added to, not replacing, the exit handler that undoes the mock
  on.exit(Sys.chmod(dirname(f$bundled), "0755"), add = TRUE)
  skip_if(file.access(dirname(f$bundled), 2) == 0, "directory is writable")
  err <- expect_error(spacyr:::resolve_openmp_conflict("python"), "could not be replaced")
  expect_match(conditionMessage(err), "Check that you can write", fixed = TRUE)
  err <- expect_error(spacyr:::openmp_link(f$bundled, f$loaded), "could not be replaced")
  expect_match(conditionMessage(err), "Check that you can write", fixed = TRUE)
  expect_false(grepl("ln -sf", conditionMessage(err), fixed = TRUE))
  Sys.chmod(dirname(f$bundled), "0755")
  expect_true(untouched(f))
})

test_that("failed publication preserves the current runtime and previous backup", {
  skip_without_links()
  for (have_backup in c(FALSE, TRUE)) {
    f <- openmp_fixture()
    if (have_backup) writeLines("an older runtime", f$backup)
    rename <- base::file.rename
    link <- spacyr:::openmp_link
    environment(link) <- list2env(list(file.rename = function(from, to) {
      if (identical(to, f$bundled)) return(FALSE)
      rename(from, to)
    }), parent = environment(link))
    expect_error(link(f$bundled, f$loaded), "could not be put in place")
    expect_false(spacyr:::is_link(f$bundled))
    expect_identical(readLines(f$bundled), "torch's runtime")
    if (have_backup) expect_identical(readLines(f$backup), "an older runtime")
    else expect_false(file.exists(f$backup))
    expect_length(list.files(dirname(f$bundled), pattern = "^\\.spacyr-openmp-",
                             all.files = TRUE), 0)
  }
})

# The lock --------------------------------------------------------------

test_that("a session that changes nothing shares the lock, and keeps it for loading", {
  skip_without_links()
  local_fix(NULL)
  # an environment that this session may not change, with a link made by
  # hand that points to the loaded runtime
  f <- openmp_fixture()
  file.remove(f$bundled)
  file.symlink(f$loaded, f$bundled)
  before <- list.files(dirname(f$bundled), all.files = TRUE, no.. = TRUE)
  mock_openmp(f$bundled, f$loaded, managed = FALSE, check = counted)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  # tested under the shared lock, which stays held: no other session can
  # change the link between the test and the loading of torch
  expect_identical(probes$n, 1L)
  expect_identical(lock_log$events, c("open", "shared"))
  expect_false(is.null(spacyr:::spacyr_env$openmp_lock))
  # and nothing is written to the environment, not even the record
  expect_identical(list.files(dirname(f$bundled), all.files = TRUE, no.. = TRUE), before)

  # a failed test is an error, and the lock is released
  mock_openmp(f$bundled, f$loaded, managed = FALSE, check = fails)
  expect_error(spacyr:::resolve_openmp_conflict("python"),
               "The environment was left unchanged")
  expect_identical(lock_log$events, c("open", "shared", "close"))
  expect_null(spacyr:::spacyr_env$openmp_lock)
  expect_identical(Sys.readlink(f$bundled), f$loaded)

  # with the record that a session that may change it left, no test is run
  mock_openmp(f$bundled, f$loaded, managed = TRUE, check = counted)
  expect_silent(spacyr:::resolve_openmp_conflict("python"))
  expect_true(file.exists(f$stamp))
  mock_openmp(f$bundled, f$loaded, managed = FALSE,
              check = function(...) stop("torch must not be tested again"))
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_identical(lock_log$events, c("open", "shared"))
})

test_that("a conflict in an environment that may not be changed releases the lock", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  mock_openmp(f$bundled, f$loaded, managed = FALSE)
  expect_error(spacyr:::resolve_openmp_conflict("python"), "does not manage")
  # only ever shared: the session waited for no one, and made no one wait
  expect_identical(lock_log$events, c("open", "shared", "close"))
  expect_true(untouched(f))
})

test_that("a directory that cannot be locked is an error", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  module <- mock_module(f$bundled, f$loaded)
  module$lock_try <- function(fd, exclusive) stop("Operation not supported")
  mock_openmp(f$bundled, f$loaded, module = module)
  err <- expect_error(spacyr:::resolve_openmp_conflict("python"), "cannot be locked")
  expect_match(conditionMessage(err), "Operation not supported", fixed = TRUE)
  expect_true(untouched(f))
  expect_identical(utils::tail(lock_log$events, 1), "close")
  expect_null(spacyr:::spacyr_env$openmp_lock)
})

test_that("waiting for another session's lock ends with an error", {
  skip_without_links()
  f <- openmp_fixture()
  module <- mock_module(f$bundled, f$loaded)
  module$lock_try <- function(fd, exclusive) FALSE
  started <- Sys.time()
  expect_error(spacyr:::openmp_lock(module, f$bundled, exclusive = FALSE, wait = 0.5),
               "Another process has been changing")
  expect_gt(as.numeric(difftime(Sys.time(), started, units = "secs")), 0.4)
  expect_identical(utils::tail(lock_log$events, 1), "close")
})

test_that("a session that does not get the exclusive lock looks again, and gives up in time", {
  skip_without_links()
  local_fix(NULL)
  # other sessions share the lock for a while, as they do while loading spaCy
  f <- openmp_fixture()
  module <- mock_module(f$bundled, f$loaded)
  refused <- 0L
  try_lock <- module$lock_try
  module$lock_try <- function(fd, exclusive) {
    if (exclusive && refused < 2L) {
      refused <<- refused + 1L
      lock_log$events <- c(lock_log$events, "refused")
      return(FALSE)
    }
    try_lock(fd, exclusive)
  }
  mock_openmp(f$bundled, f$loaded, module = module, check = counted)
  expect_message(expect_true(spacyr:::resolve_openmp_conflict("python")),
                 "replaced by a link")
  # its share is given up before each request, never kept while waiting
  expect_identical(lock_log$events,
                   c("open", "shared", "unlock", "refused", "shared", "unlock", "refused",
                     "shared", "unlock", "exclusive", "shared"))
  expect_identical(probes$n, 1L)

  # another session does the work in the meantime: nothing is left to do
  f <- openmp_fixture()
  module <- mock_module(f$bundled, f$loaded)
  try_lock <- module$lock_try
  real_link <- spacyr:::openmp_link
  module$lock_try <- function(fd, exclusive) {
    if (!exclusive) return(try_lock(fd, exclusive))
    real_link(f$bundled, f$loaded)
    spacyr:::openmp_mark_verified(module, f$bundled)
    FALSE
  }
  mock_openmp(f$bundled, f$loaded, module = module, check = counted)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_identical(probes$n, 0L)
  expect_identical(Sys.readlink(f$bundled), f$loaded)

  # they never let go
  f <- openmp_fixture()
  module <- mock_module(f$bundled, f$loaded)
  try_lock <- module$lock_try
  module$lock_try <- function(fd, exclusive) !exclusive && try_lock(fd, exclusive)
  mock_openmp(f$bundled, f$loaded, module = module)
  started <- Sys.time()
  expect_error(spacyr:::resolve_openmp_conflict("python", wait = 0.5),
               "while it needs to be changed")
  expect_gt(as.numeric(difftime(Sys.time(), started, units = "secs")), 0.4)
  expect_true(untouched(f))
  expect_identical(utils::tail(lock_log$events, 1), "close")
})

test_that("a change that another session made while this one waited is accepted", {
  skip_without_links()
  local_fix(NULL)
  real_lock <- spacyr:::openmp_lock
  real_link <- spacyr:::openmp_link
  for (recorded in c(TRUE, FALSE)) {
    f <- openmp_fixture()
    mock_openmp(f$bundled, f$loaded, check = counted)
    # the other session finishes just before this one gets the lock: with
    # its test passed and recorded, or with the link made and no more
    waited <- FALSE
    local_mocked_bindings(
      openmp_lock = function(omp, bundled, exclusive, ..., lock = NULL) {
        if (!waited) {
          waited <<- TRUE
          real_link(bundled, f$loaded)
          if (recorded) spacyr:::openmp_mark_verified(omp, bundled)
        }
        real_lock(omp, bundled, exclusive, ..., lock = lock)
      },
      openmp_link = function(...) stop("the runtime must not be linked again"),
      .package = "spacyr")
    expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
    expect_identical(Sys.readlink(f$bundled), f$loaded)
    expect_identical(readLines(f$backup), "torch's runtime")
    # a link whose test is not on record may never have finished it
    expect_identical(probes$n, if (recorded) 0L else 1L)
    expect_true(file.exists(f$stamp))
    spacyr:::openmp_release()
  }
})

test_that("sessions that keep undoing each other's change end with an error", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  mock_openmp(f$bundled, f$loaded)
  rounds <- 0L
  local_mocked_bindings(openmp_repair = function(omp, bundled, python) {
    rounds <<- rounds + 1L
    FALSE
  }, .package = "spacyr")
  expect_error(spacyr:::resolve_openmp_conflict("python"), "keep changing")
  expect_identical(rounds, 3L)
  expect_identical(utils::tail(lock_log$events, 1), "close")
})

test_that("errors and interrupts in the test put the runtime back before unlocking", {
  skip_without_links()
  local_fix(NULL)
  for (interrupted in c(FALSE, TRUE)) {
    f <- openmp_fixture()
    mock_openmp(f$bundled, f$loaded, check = function(...) {
      if (interrupted)
        stop(structure(list(message = "interrupted", call = NULL),
                       class = c("interrupt", "condition")))
      stop("probe could not start")
    })
    if (interrupted) {
      caught <- tryCatch(spacyr:::resolve_openmp_conflict("python"),
                          interrupt = function(e) TRUE)
      expect_true(caught)
    } else expect_error(spacyr:::resolve_openmp_conflict("python"), "probe could not start")
    expect_true(untouched(f))
    expect_identical(utils::tail(lock_log$events, 1), "close")
    # torch's own runtime was back when the lock was given up
    expect_false(lock_log$link_at_close)
    expect_null(spacyr:::spacyr_env$openmp_lock)
  }
})

# The record of a passed test ------------------------------------------

test_that("a link is tested again when what was tested has changed", {
  skip_without_links()
  local_fix(NULL)
  changes <- list(
    "R's runtime" = function(f) writeLines("a newer R's runtime", f$loaded),
    "a library of torch" = function(f) writeLines("a newer library", f$library),
    "torch's own runtime" = function(f) writeLines("another original", f$backup),
    "the record" = function(f) writeLines("something else", f$stamp),
    "the record is gone" = function(f) file.remove(f$stamp))
  for (what in names(changes)) {
    f <- openmp_fixture()
    mock_openmp(f$bundled, f$loaded, check = counted)
    suppressMessages(spacyr:::resolve_openmp_conflict("python"))
    expect_identical(probes$n, 1L, info = what)
    expect_silent(spacyr:::resolve_openmp_conflict("python"))
    expect_identical(probes$n, 1L, info = what)

    changes[[what]](f)
    expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
    expect_identical(probes$n, 2L, info = what)
    # the link stays, tested as it is now
    expect_identical(Sys.readlink(f$bundled), f$loaded, info = what)
    expect_silent(spacyr:::resolve_openmp_conflict("python"))
    expect_identical(probes$n, 2L, info = what)
  }
})

test_that("a test that fails or does not finish leaves no record", {
  skip_without_links()
  local_fix(NULL)
  # a link that passed its test, and then a runtime that changed
  setup <- function() {
    f <- openmp_fixture()
    mock_openmp(f$bundled, f$loaded)
    suppressMessages(spacyr:::resolve_openmp_conflict("python"))
    writeLines("a newer R's runtime", f$loaded)
    f
  }
  f <- setup()
  expect_true(file.exists(f$stamp))
  mock_openmp(f$bundled, f$loaded, check = function(...)
    stop(structure(list(message = "interrupted", call = NULL),
                   class = c("interrupt", "condition"))))
  expect_true(tryCatch(spacyr:::resolve_openmp_conflict("python"),
                       interrupt = function(e) TRUE))
  expect_false(file.exists(f$stamp))
  # the link, which this session did not make, stays for the next to test
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  mock_openmp(f$bundled, f$loaded, check = counted)
  expect_silent(spacyr:::resolve_openmp_conflict("python"))
  expect_identical(probes$n, 1L)
  expect_true(file.exists(f$stamp))

  f <- setup()
  mock_openmp(f$bundled, f$loaded, check = fails)
  expect_error(spacyr:::resolve_openmp_conflict("python"),
               "PyTorch's own runtime was put back")
  expect_true(untouched(f))
})

test_that("the record is removed before the runtime is changed", {
  skip_without_links()
  local_fix(NULL)
  f <- openmp_fixture()
  writeLines("the record of an earlier test", f$stamp)
  mock_openmp(f$bundled, f$loaded)
  real_link <- spacyr:::openmp_link
  recorded_at_link <- NA
  local_mocked_bindings(openmp_link = function(bundled, target) {
    recorded_at_link <<- file.exists(f$stamp)
    real_link(bundled, target)
  }, .package = "spacyr")
  suppressMessages(spacyr:::resolve_openmp_conflict("python"))
  expect_false(recorded_at_link)
  expect_true(file.exists(f$stamp))

  # a record that cannot be removed stops the change
  f <- openmp_fixture()
  mock_openmp(f$bundled, f$loaded)
  local_mocked_bindings(openmp_unmark = function(bundled) FALSE, .package = "spacyr")
  expect_error(spacyr:::resolve_openmp_conflict("python"), "could not be removed")
  expect_false(spacyr:::is_link(f$bundled))
})

test_that("a link that this session has tested is used even if no record was written", {
  skip_without_links()
  local_fix(NULL)
  f <- openmp_fixture()
  mock_openmp(f$bundled, f$loaded, check = counted)
  local_mocked_bindings(openmp_mark_verified = function(omp, bundled) invisible(FALSE),
                        .package = "spacyr")
  expect_message(expect_true(spacyr:::resolve_openmp_conflict("python")),
                 "replaced by a link")
  expect_identical(probes$n, 1L)
  expect_false(file.exists(f$stamp))
  expect_identical(Sys.readlink(f$bundled), f$loaded)
})

# A link without a backup of torch's own runtime -----------------------

# a link made by hand, as with `ln -sf`: torch's own runtime is gone
hand_made_link <- function(dangling = FALSE) {
  f <- openmp_fixture()
  f$other <- file.path(dirname(f$loaded), "another-libomp.dylib")
  if (!dangling) writeLines("another runtime", f$other)
  file.remove(f$bundled)
  file.symlink(f$other, f$bundled)
  f
}

test_that("a link without a backup is pointed at the loaded runtime", {
  skip_without_links()
  local_fix(NULL)
  for (dangling in c(FALSE, TRUE)) {
    f <- hand_made_link(dangling)
    mock_openmp(f$bundled, f$loaded, check = counted)
    msg <- tryCatch(spacyr:::resolve_openmp_conflict("python"),
                    message = function(m) conditionMessage(m))
    expect_match(msg, "replaced by a link", fixed = TRUE)
    # there is no original to speak of
    expect_false(grepl("original is kept", msg, fixed = TRUE))
    spacyr:::openmp_release()
    f <- hand_made_link(dangling)
    mock_openmp(f$bundled, f$loaded, check = counted)
    expect_true(suppressMessages(spacyr:::resolve_openmp_conflict("python")))
    expect_identical(Sys.readlink(f$bundled), f$loaded)
    expect_identical(probes$n, 1L)
    expect_false(file.exists(f$backup))
    # the link it was is kept only until the test has passed
    expect_false(spacyr:::is_link(f$previous))
    expect_true(file.exists(f$stamp))
    expect_true(no_staging(f))
  }
})

test_that("the link that was replaced comes back when torch fails its test", {
  skip_without_links()
  local_fix(NULL)
  for (dangling in c(FALSE, TRUE)) {
    # the test fails
    f <- hand_made_link(dangling)
    kept_during_test <- NA
    mock_openmp(f$bundled, f$loaded, check = function(python, ...) {
      kept_during_test <<- identical(Sys.readlink(f$previous), f$other) &&
        identical(Sys.readlink(f$bundled), f$loaded)
      fails(python, ...)
    })
    err <- expect_error(spacyr:::resolve_openmp_conflict("python"),
                        "failed a test of loading and computing with")
    expect_match(conditionMessage(err), "put back as it was before", fixed = TRUE)
    expect_match(conditionMessage(err), "Reinstall torch", fixed = TRUE)
    # while the test ran, the link it was stood beside the new one
    expect_true(kept_during_test)
    expect_identical(Sys.readlink(f$bundled), f$other)
    expect_false(spacyr:::is_link(f$previous))
    expect_false(file.exists(f$stamp))
    expect_false(file.exists(f$backup))
    expect_true(no_staging(f))

    # the test is interrupted
    f <- hand_made_link(dangling)
    mock_openmp(f$bundled, f$loaded, check = function(...)
      stop(structure(list(message = "interrupted", call = NULL),
                     class = c("interrupt", "condition"))))
    expect_true(tryCatch(spacyr:::resolve_openmp_conflict("python"),
                         interrupt = function(e) TRUE))
    expect_identical(Sys.readlink(f$bundled), f$other)
    expect_false(spacyr:::is_link(f$previous))
    expect_false(file.exists(f$stamp))
  }
})

test_that("a later session recovers a change whose session ended during the test", {
  skip_without_links()
  local_fix(NULL)
  # as the session that ended left it: the new link, the link it was beside
  # it, and no record of a test
  interrupted_change <- function() {
    f <- hand_made_link()
    spacyr:::openmp_link(f$bundled, f$loaded)
    expect_identical(Sys.readlink(f$bundled), f$loaded)
    expect_identical(Sys.readlink(f$previous), f$other)
    f
  }
  # the test passes now: the new link stays
  f <- interrupted_change()
  mock_openmp(f$bundled, f$loaded, check = counted)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_identical(probes$n, 1L)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_false(spacyr:::is_link(f$previous))
  expect_true(file.exists(f$stamp))

  # the test fails: the link is again what it was before the other session
  f <- interrupted_change()
  mock_openmp(f$bundled, f$loaded, check = fails)
  expect_error(spacyr:::resolve_openmp_conflict("python"), "put back as it was before")
  expect_identical(Sys.readlink(f$bundled), f$other)
  expect_false(spacyr:::is_link(f$previous))

  # a second change before any test has passed keeps the first link kept
  f <- interrupted_change()
  third <- file.path(dirname(f$loaded), "third-libomp.dylib")
  writeLines("a third runtime", third)
  spacyr:::openmp_link(f$bundled, third)
  expect_identical(Sys.readlink(f$bundled), third)
  expect_identical(Sys.readlink(f$previous), f$other)
})

test_that("a link with no backup and nothing kept is left as it is when torch fails", {
  skip_without_links()
  local_fix(NULL)
  # made by hand, and pointing to the loaded runtime already
  f <- openmp_fixture()
  file.remove(f$bundled)
  file.symlink(f$loaded, f$bundled)
  mock_openmp(f$bundled, f$loaded, check = fails)
  err <- expect_error(spacyr:::resolve_openmp_conflict("python"), "left as it is")
  expect_match(conditionMessage(err), "Reinstall torch", fixed = TRUE)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
})

test_that("a failed step of replacing a link without a backup leaves it as it was", {
  skip_without_links()
  f <- hand_made_link()
  rename <- base::file.rename
  link <- spacyr:::openmp_link
  environment(link) <- list2env(list(file.rename = function(from, to) {
    if (identical(to, f$bundled)) return(FALSE)
    rename(from, to)
  }), parent = environment(link))
  err <- expect_error(link(f$bundled, f$loaded), "could not be put in place")
  expect_identical(Sys.readlink(f$bundled), f$other)
  expect_false(spacyr:::is_link(f$previous))
  expect_true(no_staging(f))

  # what is in the way is named, and writing is not blamed for it
  f <- hand_made_link()
  writeLines("in the way", f$previous)
  err <- expect_error(spacyr:::openmp_link(f$bundled, f$loaded), "in the way")
  expect_false(grepl("Check that you can write", conditionMessage(err), fixed = TRUE))
  expect_identical(Sys.readlink(f$bundled), f$other)
  f <- openmp_fixture()
  err <- expect_error(spacyr:::openmp_link(f$bundled, file.path(tempdir(), "no-runtime")),
                      "the target is not a regular file")
  expect_false(grepl("Check that you can write", conditionMessage(err), fixed = TRUE))
  expect_true(untouched(f))
})

test_that("untrusted backups and failed restore renames are rejected", {
  skip_without_links()
  for (kind in c("directory", "symlink", "dangling")) {
    f <- openmp_fixture()
    if (kind == "directory") dir.create(f$backup)
    else file.symlink(if (kind == "symlink") f$loaded else paste0(f$loaded, ".gone"), f$backup)
    expect_error(spacyr:::openmp_link(f$bundled, f$loaded), "backup is not a regular file")
    expect_false(spacyr:::openmp_restore(f$bundled))
    expect_identical(readLines(f$bundled), "torch's runtime")
    expect_true(file.exists(f$backup) || spacyr:::is_link(f$backup))
  }
  f <- openmp_fixture()
  spacyr:::openmp_link(f$bundled, f$loaded)
  restore <- spacyr:::openmp_restore
  environment(restore) <- list2env(list(file.rename = function(...) FALSE),
                                   parent = environment(restore))
  expect_false(restore(f$bundled))
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")
})

test_that("staging failures preserve existing backups and leave no temporary files", {
  skip_without_links()
  for (step in c("link", "backup", "corrupt-backup", "publish-backup")) {
    f <- openmp_fixture()
    writeLines("previous runtime", f$backup)
    link <- spacyr:::openmp_link
    bindings <- switch(step,
      link = list(file.symlink = function(...) FALSE),
      backup = list(file.link = function(...) FALSE, file.copy = function(...) FALSE),
      `corrupt-backup` = list(file.link = function(...) FALSE,
        file.copy = function(from, to, ...) {
          writeBin(raw(file.size(from)), to)
          TRUE
        }),
      `publish-backup` = list(file.rename = function(...) FALSE))
    environment(link) <- list2env(bindings, parent = environment(link))
    expect_error(link(f$bundled, f$loaded), "could not be")
    expect_identical(readLines(f$bundled), "torch's runtime")
    expect_identical(readLines(f$backup), "previous runtime")
    expect_length(list.files(dirname(f$bundled), pattern = "^\\.spacyr-openmp-",
                             all.files = TRUE), 0)
  }
})

test_that("failed verification after publication rolls back runtime and backup", {
  skip_without_links()
  for (have_backup in c(FALSE, TRUE)) {
    f <- openmp_fixture()
    if (have_backup) writeLines("previous runtime", f$backup)
    link <- spacyr:::openmp_link
    environment(link) <- list2env(list(is_link = function(path) {
      if (identical(path, f$bundled)) return(FALSE)
      spacyr:::is_link(path)
    }), parent = environment(link))
    expect_error(link(f$bundled, f$loaded), "link is not in place")
    expect_identical(readLines(f$bundled), "torch's runtime")
    if (have_backup) expect_identical(readLines(f$backup), "previous runtime")
    else expect_false(file.exists(f$backup))
    expect_length(list.files(dirname(f$bundled), pattern = "^\\.spacyr-openmp-",
                             all.files = TRUE), 0)
  }
  # A failed attempt to repair a link preserves its exact previous target.
  f <- openmp_fixture()
  gone <- paste0(f$loaded, ".gone")
  file.rename(f$bundled, f$backup)
  file.symlink(gone, f$bundled)
  link <- spacyr:::openmp_link
  environment(link) <- list2env(list(is_link = function(path) {
    if (identical(path, f$bundled) && identical(Sys.readlink(path), f$loaded)) return(FALSE)
    spacyr:::is_link(path)
  }), parent = environment(link))
  expect_error(link(f$bundled, f$loaded), "link is not in place")
  expect_identical(Sys.readlink(f$bundled), gone)
  expect_identical(readLines(f$backup), "torch's runtime")
})

test_that("a dangling link without a usable backup stops initialization", {
  skip_without_links()
  f <- openmp_fixture()
  file.remove(f$bundled)
  file.symlink(paste0(f$loaded, ".gone"), f$bundled)
  mock_openmp(f$bundled, character())
  local_fix(NULL)
  expect_error(spacyr:::resolve_openmp_conflict("python"), "could NOT be put back")
  expect_true(spacyr:::is_link(f$bundled))
})

test_that("the probe times out and reports launch failures without requiring torch", {
  skip_without_links()
  python <- tempfile("python with spaces ")
  writeLines(c("#!/bin/sh", "exec sleep 10"), python)
  Sys.chmod(python, "0700")
  on.exit(unlink(python), add = TRUE)
  check <- spacyr:::openmp_check_torch(python, timeout = 1)
  expect_false(check$ok)
  expect_true(check$timed_out)
  check <- spacyr:::openmp_check_torch(paste0(python, ".missing"))
  expect_false(check$ok)
  expect_false(check$timed_out)
})

test_that("R's runtime is linked by the path that does not name R's version", {
  skip_without_links()
  f <- openmp_fixture()
  module <- mock_module(f$bundled, f$loaded)
  versioned <- file.path(dirname(f$loaded), "versioned.dylib")
  file.symlink(f$loaded, versioned)
  expect_identical(spacyr:::openmp_link_target(module, f$loaded, r_runtime = versioned),
                   versioned)
  expect_identical(spacyr:::openmp_link_target(module, f$bundled, r_runtime = versioned),
                   f$bundled)
  expect_identical(
    spacyr:::openmp_link_target(module, f$loaded,
                                r_runtime = file.path(tempdir(), "none")),
    f$loaded)
})

# The lock and the record, with the Python module itself ---------------

# The output so far of a process started without waiting for it: none before
# the process has created the file
read_log <- function(log) {
  if (file.exists(log)) readLines(log, warn = FALSE) else character()
}

# the Python module as spacy_initialize() loads it, or skip
real_openmp_module <- function() {
  skip_on_cran()
  skip_on_os("windows")
  skip_if_not(spacy_is_installed())
  skip_if(methods::is(try(spacy_initialize(), silent = TRUE), "try-error"),
          "Can't initialize")
  spacy_finalize()
  spacyr:::load_spacyr_module("spacyr_openmp")
}

# Another process, which locks a directory with the module, says so by
# creating the file `ready`, and holds the lock for some seconds or until it
# is killed. Returns the name of a file with its output.
other_process_locks <- function(directory, exclusive, seconds, ready) {
  code <- paste(c(
    "import sys, time",
    "sys.path.insert(0, sys.argv[1])",
    "import spacyr_openmp as omp",
    "fd = omp.lock_open(sys.argv[2])",
    "assert omp.lock_try(fd, sys.argv[3] == 'exclusive')",
    "open(sys.argv[5], 'w').close()",
    "time.sleep(float(sys.argv[4]))"), collapse = "; ")
  log <- tempfile("lock-holder")
  system2(reticulate::py_config()$python,
          c("-c", shQuote(code), shQuote(system.file("python", package = "spacyr")),
            shQuote(directory), if (exclusive) "exclusive" else "shared", seconds,
            shQuote(ready)),
          wait = FALSE, stdout = log, stderr = log)
  started <- Sys.time()
  while (!file.exists(ready) && difftime(Sys.time(), started, units = "secs") < 20)
    Sys.sleep(0.05)
  if (!file.exists(ready))
    stop("the other process did not lock: ", paste(read_log(log), collapse = "\n"))
  log
}

test_that("sessions share the lock, and a session that changes the runtime excludes them", {
  omp <- real_openmp_module()
  f <- openmp_fixture()
  before <- list.files(dirname(f$bundled), all.files = TRUE, no.. = TRUE)

  # another process holds the lock exclusively
  ready <- tempfile("ready")
  other_process_locks(dirname(f$bundled), exclusive = TRUE, seconds = 3, ready)
  expect_error(spacyr:::openmp_lock(omp, f$bundled, exclusive = FALSE, wait = 0.3),
               "Another process has been changing")
  expect_error(spacyr:::openmp_lock(omp, f$bundled, exclusive = TRUE, wait = 0.3),
               "Another process has been changing")
  # until it ends: the lock is then free, whatever its age, with nothing to
  # clean up
  lock <- spacyr:::openmp_lock(omp, f$bundled, exclusive = TRUE, wait = 10)
  expect_false(is.null(lock))

  # this session's exclusive lock keeps another process out, and its shared
  # lock lets it in
  expect_false(omp$lock_try(omp$lock_open(dirname(f$bundled)), FALSE))
  lock <- spacyr:::openmp_lock(omp, f$bundled, exclusive = FALSE, lock = lock)
  ready <- tempfile("ready")
  other_process_locks(dirname(f$bundled), exclusive = FALSE, seconds = 2, ready)
  # while they share it, neither can change the runtime
  expect_error(spacyr:::openmp_lock(omp, f$bundled, exclusive = TRUE, wait = 0.3, lock = lock),
               "Another process has been changing")
  spacyr:::openmp_unlock(lock)

  # locking leaves nothing in the directory
  expect_identical(list.files(dirname(f$bundled), all.files = TRUE, no.. = TRUE), before)
})

test_that("a lock ends with its process, and needs no right to write", {
  omp <- real_openmp_module()
  f <- openmp_fixture()
  # the holder is killed while it holds the lock
  ready <- tempfile("ready")
  other_process_locks(dirname(f$bundled), exclusive = TRUE, seconds = 60, ready)
  expect_error(spacyr:::openmp_lock(omp, f$bundled, exclusive = TRUE, wait = 0.3),
               "Another process has been changing")
  system2("pkill", c("-f", shQuote(ready)))
  lock <- spacyr:::openmp_lock(omp, f$bundled, exclusive = TRUE, wait = 10)
  expect_false(is.null(lock))
  spacyr:::openmp_unlock(lock)

  # an environment that this user cannot write to: its directory can be
  # locked all the same, so its users wait for whoever changes it
  Sys.chmod(dirname(f$bundled), "0555")
  on.exit(Sys.chmod(dirname(f$bundled), "0755"), add = TRUE)
  skip_if(file.access(dirname(f$bundled), 2) == 0, "directory is writable")
  ready <- tempfile("ready")
  other_process_locks(dirname(f$bundled), exclusive = TRUE, seconds = 2, ready)
  expect_error(spacyr:::openmp_lock(omp, f$bundled, exclusive = FALSE, wait = 0.3),
               "Another process has been changing")
  lock <- spacyr:::openmp_lock(omp, f$bundled, exclusive = FALSE, wait = 10)
  expect_false(is.null(lock))
  spacyr:::openmp_unlock(lock)

  # a directory that is not there cannot be locked
  expect_error(spacyr:::openmp_lock(omp, file.path(tempdir(), "none", "libomp.dylib"),
                                    exclusive = FALSE), "cannot be locked")
})

# Several sessions that find the conflict at the same time, as when parallel
# workers start: each shares the lock, and all want it exclusively. Run as R
# processes of their own, with the module's lock and the fixture's runtimes.
test_that("sessions that start together all get through, one making the change", {
  omp <- real_openmp_module()
  f <- openmp_fixture()
  python <- reticulate::py_config()$python
  # Each session loads the copy of spacyr under test, and replaces in its
  # namespace what stands for the environment. (Copies of the functions as
  # text would not do: once instrumented to measure coverage, their text no
  # longer parses to the same code.)
  script <- tempfile(fileext = ".R")
  writeLines(c(
    paste0(".libPaths(", paste(deparse(.libPaths()), collapse = ""), ")"),
    "args <- commandArgs(TRUE)",
    "if (nzchar(args[4])) pkgload::load_all(args[4], quiet = TRUE) else library(spacyr)",
    "ns <- asNamespace('spacyr')",
    "replace <- function(name, value) {",
    "  unlockBinding(name, ns)",
    "  assign(name, value, envir = ns)",
    "  lockBinding(name, ns)",
    "}",
    # the module's own lock, description of files and comparison of files,
    # with the runtimes of the fixture
    "omp <- reticulate::import_from_path('spacyr_openmp', path = args[1])",
    "module <- list(torch_runtime = function() args[2],",
    "               loaded_runtimes = function() list(args[3]),",
    "               torch_imported = function() FALSE,",
    "               same_file = omp$same_file, fingerprint = omp$fingerprint,",
    "               lock_open = omp$lock_open, lock_try = omp$lock_try,",
    "               lock_unlock = omp$lock_unlock, lock_close = omp$lock_close)",
    "replace('load_spacyr_module', function(name = 'spacyr_bridge') module)",
    "replace('openmp_env_managed', function(bundled) TRUE)",
    # the test of torch takes a moment, and loading spaCy afterwards another
    "replace('openmp_check_torch', function(python, ...) {",
    "  Sys.sleep(0.5)",
    "  cat('tested\\n')",
    "  list(ok = TRUE, timed_out = FALSE, output = character())",
    "})",
    "started <- Sys.time()",
    "linked <- suppressMessages(ns$resolve_openmp_conflict('python', wait = 60))",
    "Sys.sleep(0.5)",
    "ns$openmp_release()",
    "cat(if (linked) 'linked' else 'found', 'in',",
    "    round(as.numeric(difftime(Sys.time(), started, units = 'secs')), 1), '\\n')"),
    script)
  # the copy of spacyr under test: its source when loaded by devtools
  ns <- asNamespace("spacyr")
  source_dir <- if (exists(".__DEVTOOLS__", envir = ns, inherits = FALSE))
    getNamespaceInfo(ns, "path") else ""
  logs <- replicate(4, tempfile("session"))
  old <- Sys.getenv("RETICULATE_PYTHON", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RETICULATE_PYTHON")
          else Sys.setenv(RETICULATE_PYTHON = old), add = TRUE)
  Sys.setenv(RETICULATE_PYTHON = python)
  for (log in logs)
    system2(file.path(R.home("bin"), "Rscript"),
            c("--vanilla", shQuote(script),
              shQuote(c(system.file("python", package = "spacyr"), f$bundled, f$loaded,
                        source_dir))),
            wait = FALSE, stdout = log, stderr = log)
  finished <- function() all(vapply(logs, function(log)
    any(grepl("^(linked|found) in |^Error|Execution halted", read_log(log))), logical(1)))
  started <- Sys.time()
  while (!finished() && difftime(Sys.time(), started, units = "secs") < 90) Sys.sleep(0.2)
  out <- lapply(logs, read_log)
  info <- paste(unlist(out), collapse = "\n")
  results <- unlist(lapply(out, grep, pattern = "^(linked|found) in ", value = TRUE))
  # every session got through, in far less than the time it would wait
  expect_length(results, length(logs))
  expect_identical(sum(startsWith(results, "linked")), 1L, info = info)
  # and only the one that made the change tested it
  expect_identical(sum(unlist(out) == "tested"), 1L, info = info)
  seconds <- as.numeric(sub("^(linked|found) in ", "", results))
  expect_true(all(seconds < 30), info = info)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")
  expect_true(file.exists(f$stamp))
  expect_true(no_staging(f))
})

test_that("a session waits for another's change and its test, or its undoing", {
  omp <- real_openmp_module()
  local_fix(NULL)
  for (undone in c(FALSE, TRUE)) {
    f <- openmp_fixture()
    ready <- tempfile("ready")
    done <- tempfile("done")
    # another process replaces the runtime by a link under the exclusive
    # lock, takes a while over its test, and then leaves the link or puts
    # torch's own runtime back
    code <- paste(c(
      "import os, sys, time",
      "sys.path.insert(0, sys.argv[1])",
      "import spacyr_openmp as omp",
      "bundled, loaded, ready, done, undone = sys.argv[2:7]",
      "fd = omp.lock_open(os.path.dirname(bundled))",
      "assert omp.lock_try(fd, True)",
      "os.rename(bundled, bundled + '.orig')",
      "os.symlink(loaded, bundled)",
      "open(ready, 'w').close()",
      "time.sleep(1.5)",
      "undone == 'TRUE' and os.replace(bundled + '.orig', bundled)",
      "open(done, 'w').close()"), collapse = "; ")
    log <- tempfile("writer")
    system2(reticulate::py_config()$python,
            c("-c", shQuote(code), shQuote(system.file("python", package = "spacyr")),
              shQuote(c(f$bundled, f$loaded, ready, done)), as.character(undone)),
            wait = FALSE, stdout = log, stderr = log)
    started <- Sys.time()
    while (!file.exists(ready) && difftime(Sys.time(), started, units = "secs") < 20)
      Sys.sleep(0.02)
    expect_true(file.exists(ready), info = paste(read_log(log), collapse = "\n"))
    if (!file.exists(ready)) next

    # this session: the mocked runtimes, and the module's own lock
    module <- mock_module(f$bundled, f$loaded)
    module[c("lock_open", "lock_try", "lock_close")] <-
      list(omp$lock_open, omp$lock_try, omp$lock_close)
    finished_first <- NA
    mock_openmp(f$bundled, f$loaded, module = module, check = function(python, ...) {
      finished_first <<- file.exists(done)
      counted(python, ...)
    })
    if (undone) expect_message(spacyr:::resolve_openmp_conflict("python"), "replaced by a link")
    else expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
    # it did not look at the link while the other process was at work
    expect_true(file.exists(done))
    expect_true(finished_first)
    expect_identical(probes$n, 1L)
    expect_identical(Sys.readlink(f$bundled), f$loaded)
    expect_identical(readLines(f$backup), "torch's runtime")
    spacyr:::openmp_release()
  }
})

test_that("the Python module describes what a test of torch vouches for", {
  omp <- real_openmp_module()
  f <- openmp_fixture()
  describe <- function() as.character(unlist(omp$fingerprint(f$bundled)))
  # a file's time of change can be too coarse to tell two writes apart
  rewrite <- function(path, text) {
    writeLines(text, path)
    Sys.setFileTime(path, Sys.time() + sample(100:10000, 1))
  }
  spacyr:::openmp_link(f$bundled, f$loaded)
  first <- describe()
  expect_true(length(first) > 4)
  expect_identical(describe(), first)
  expect_true(any(grepl(basename(f$library), first, fixed = TRUE)))
  # what spacyr keeps beside the runtime is not part of it
  writeLines("a record", f$stamp)
  file.symlink(f$loaded, f$previous)
  writeLines("staged", file.path(dirname(f$bundled), ".spacyr-openmp-1"))
  expect_identical(describe(), first)

  rewrite(f$loaded, "a newer R's runtime")
  second <- describe()
  expect_false(identical(second, first))
  rewrite(f$library, "a newer library")
  third <- describe()
  expect_false(identical(third, second))
  rewrite(f$backup, "another original")
  fourth <- describe()
  expect_false(identical(fourth, third))
  writeLines("a new library", file.path(dirname(f$bundled), "libtorch_new.dylib"))
  fifth <- describe()
  expect_false(identical(fifth, fourth))
  # the same runtime by another path
  other <- file.path(dirname(f$loaded), "other-name.dylib")
  file.link(f$loaded, other)
  file.remove(f$bundled)
  file.symlink(other, f$bundled)
  expect_false(identical(describe(), fifth))
  # a link without its target has nothing to describe
  file.remove(f$bundled)
  file.symlink(file.path(dirname(f$loaded), "gone"), f$bundled)
  expect_null(omp$fingerprint(f$bundled))

  # the record, written and read with the module's description
  f <- openmp_fixture()
  spacyr:::openmp_link(f$bundled, f$loaded)
  expect_false(spacyr:::openmp_verified(omp, f$bundled))
  expect_true(spacyr:::openmp_mark_verified(omp, f$bundled))
  expect_true(spacyr:::openmp_verified(omp, f$bundled))
  expect_true(no_staging(f))
  rewrite(f$loaded, "a newer R's runtime")
  expect_false(spacyr:::openmp_verified(omp, f$bundled))
  expect_true(spacyr:::openmp_unmark(f$bundled))
  expect_false(file.exists(f$stamp))
})

test_that("the Python module finds runtimes without importing torch", {
  skip_on_cran()
  skip_if_not(spacy_is_installed())
  skip_if(methods::is(try(spacy_initialize(), silent = TRUE), "try-error"),
          "Can't initialize")
  on.exit(try(spacy_finalize(), silent = TRUE), add = TRUE)
  omp <- spacyr:::load_spacyr_module("spacyr_openmp")
  # none on other systems than macOS
  loaded <- as.character(unlist(omp$loaded_runtimes()))
  if (!spacyr:::is_osx()) expect_identical(loaded, character())
  expect_true(all(basename(loaded) == "libomp.dylib"))
  bundled <- omp$torch_runtime()
  expect_true(is.null(bundled) || basename(bundled) == "libomp.dylib")
  # after spacy_initialize(), no second runtime is loaded
  if (spacyr:::is_osx() && !is.null(bundled))
    expect_identical(spacyr:::openmp_state(omp, bundled)$status, "ok")
})

test_that("the Python module compares files by their identity", {
  skip_on_cran()
  skip_on_os("windows")
  skip_if_not(spacy_is_installed())
  skip_if(methods::is(try(spacy_initialize(), silent = TRUE), "try-error"),
          "Can't initialize")
  on.exit(try(spacy_finalize(), silent = TRUE), add = TRUE)
  omp <- spacyr:::load_spacyr_module("spacyr_openmp")
  f <- openmp_fixture()
  dir <- dirname(f$loaded)
  file.symlink(f$loaded, file.path(dir, "symbolic"))
  file.link(f$loaded, file.path(dir, "hard"))
  file.copy(f$loaded, file.path(dir, "copy"))
  file.symlink(file.path(dir, "gone"), file.path(dir, "dangling"))
  expect_true(omp$same_file(f$loaded, f$loaded))
  expect_true(omp$same_file(file.path(dir, "symbolic"), f$loaded))
  # a hard link is the same file under another path
  expect_true(omp$same_file(file.path(dir, "hard"), f$loaded))
  expect_false(omp$same_file(file.path(dir, "copy"), f$loaded))
  expect_false(omp$same_file(f$bundled, f$loaded))
  # paths that do not exist are no file
  expect_false(omp$same_file(file.path(dir, "gone"), f$loaded))
  expect_false(omp$same_file(file.path(dir, "dangling"), f$loaded))
  expect_false(omp$same_file(file.path(dir, "gone"), file.path(dir, "gone")))
})

test_that("the test of torch computes with threads, and reports failure", {
  skip_on_cran()
  skip_on_os("windows")
  skip_if_not(spacy_is_installed())
  skip_if_not(all(spacyr:::py_check_installed("torch")), "torch is not installed")
  python <- Sys.getenv("RETICULATE_PYTHON", unset = reticulate::virtualenv_python(
    Sys.getenv("SPACY_PYTHON", unset = "r-spacyr")))
  check <- spacyr:::openmp_check_torch(python)
  expect_true(check$ok)
  expect_false(check$timed_out)
  expect_identical(check$output, character())
  # a Python that is not there
  check <- spacyr:::openmp_check_torch(file.path(tempdir(), "no-python"))
  expect_false(check$ok)
})

# The configuration that ended the R session (#325), in an R process of its
# own so that a failure cannot end this one: data.table has computed with R's
# OpenMP runtime, torch is installed in the Python environment, and spaCy is
# initialized and parses a document. Whatever the state of the environment,
# the process has to end normally: with spaCy working, or with the error that
# spacyr gives when it may not change the environment.
test_that("spaCy starts beside data.table and torch in a new R process (#325)", {
  skip_on_cran()
  skip_on_os(c("windows", "solaris"))
  skip_if_not(spacy_is_installed("en_core_web_sm"))
  managed <- !nzchar(Sys.getenv("RETICULATE_PYTHON"))
  # CI installs torch for this test where the conflict arises, on macOS
  if (spacyr:::is_osx() && managed &&
      identical(Sys.getenv("SPACYR_TEST_INSTALL"), "true") &&
      !all(spacyr:::py_check_installed("torch"))) {
    reticulate::py_install("torch", envname = Sys.getenv("SPACY_PYTHON", unset = "r-spacyr"))
  }
  skip_if_not(all(spacyr:::py_check_installed("torch")), "torch is not installed")
  model <- if (spacy_is_installed("en_core_web_trf")) "en_core_web_trf" else "en_core_web_sm"

  script <- tempfile(fileext = ".R")
  on.exit(unlink(script), add = TRUE)
  writeLines(c(
    ".libPaths(strsplit(Sys.getenv('SPACYR_TEST_LIBS'), .Platform$path.sep, fixed = TRUE)[[1]])",
    "fix <- Sys.getenv('SPACYR_TEST_FIX')",
    "if (nzchar(fix)) options(spacyr.openmp.fix = fix)",
    "src <- Sys.getenv('SPACYR_TEST_SOURCE')",
    "if (nzchar(src)) pkgload::load_all(src, quiet = TRUE) else library(spacyr)",
    "library(data.table)",
    "setDTthreads(2)",
    "dt <- data.table(g = rep(1:1000, 1000), x = as.numeric(1:1e6))",
    "stopifnot(nrow(dt[, .(s = sum(x)), by = g]) == 1000, !is.unsorted(fsort(dt$x)))",
    "refused <- FALSE",
    "tryCatch(spacy_initialize(Sys.getenv('SPACYR_TEST_MODEL')), error = function(e) {",
    "  if (!grepl('spacyr.openmp.fix', conditionMessage(e), fixed = TRUE)) stop(e)",
    "  refused <<- TRUE",
    "})",
    "if (refused) {",
    "  cat('SPACYR-OPENMP-TEST: refused\\n')",
    "} else {",
    "  torch <- reticulate::import('torch')",
    "  torch$set_num_threads(2L)",
    "  x <- torch$ones(c(512L, 512L))",
    "  stopifnot(torch$mm(x, x)$sum()$item() == 512^3)",
    "  parsed <- spacy_parse('Kenneth Benoit lives in Singapore.')",
    "  stopifnot(identical(parsed$token[1:2], c('Kenneth', 'Benoit')))",
    "  stopifnot(nrow(dt[, .(s = sum(x)), by = g]) == 1000)",
    "  spacy_finalize()",
    "  cat('SPACYR-OPENMP-TEST: parsed\\n')",
    "}"), script)

  # the copy of spacyr under test: its source when loaded by devtools
  ns <- asNamespace("spacyr")
  source_dir <- if (exists(".__DEVTOOLS__", envir = ns, inherits = FALSE))
    getNamespaceInfo(ns, "path") else ""
  fix <- getOption("spacyr.openmp.fix", "auto")
  vars <- c(SPACYR_TEST_LIBS = paste(.libPaths(), collapse = .Platform$path.sep),
            SPACYR_TEST_SOURCE = source_dir, SPACYR_TEST_MODEL = model,
            SPACYR_TEST_FIX = fix)
  old <- Sys.getenv(names(vars), unset = NA, names = TRUE)
  on.exit({
    Sys.unsetenv(names(old)[is.na(old)])
    if (any(!is.na(old))) do.call(Sys.setenv, as.list(old[!is.na(old)]))
  }, add = TRUE)
  do.call(Sys.setenv, as.list(vars))

  out <- suppressWarnings(system2(file.path(R.home("bin"), "Rscript"),
                                  c("--vanilla", shQuote(script)),
                                  stdout = TRUE, stderr = TRUE, timeout = 900))
  status <- attr(out, "status")
  info <- paste(utils::tail(out, 15), collapse = "\n")
  # the process ends normally: no abort ("OMP: Error #15"), no segfault
  expect_true(is.null(status) || identical(as.integer(status), 0L), info = info)
  expect_true(any(grepl("^SPACYR-OPENMP-TEST: (parsed|refused)$", out)), info = info)
  expect_false(any(grepl("OMP: Error", out, fixed = TRUE)), info = info)
  # where spacyr may change the environment, spaCy has to work
  if (identical(fix, "always") || (managed && identical(fix, "auto")))
    expect_true(any(out == "SPACYR-OPENMP-TEST: parsed"), info = info)
})
