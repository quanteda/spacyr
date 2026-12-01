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
  list(bundled = bundled, loaded = loaded, backup = paste0(bundled, ".orig"),
       lock = paste0(bundled, ".spacyr-lock"))
}

# the same file, following links, standing for os.path.samefile() in Python
same_path <- function(a, b) {
  file.exists(a) && file.exists(b) && normalizePath(a) == normalizePath(b)
}

mock_module <- function(bundled, loaded, torch_imported = FALSE) {
  list(torch_runtime = function() bundled,
       loaded_runtimes = function() as.list(loaded),
       same_file = same_path,
       torch_imported = function() torch_imported)
}

passes <- function(python, ...) list(ok = TRUE, timed_out = FALSE, output = character())
fails <- function(python, ...) list(ok = FALSE, timed_out = FALSE, output = "ImportError: no")

mock_openmp <- function(bundled, loaded, torch_imported = FALSE, check = passes,
                        managed = TRUE, env = parent.frame()) {
  module <- mock_module(bundled, loaded, torch_imported)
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

untouched <- function(f) {
  !spacyr:::is_link(f$bundled) &&
    identical(readLines(f$bundled), "torch's runtime") &&
    !file.exists(f$backup) && !file.exists(f$lock)
}

skip_without_links <- function() {
  skip_on_os("windows")
}

test_that("torch's runtime is replaced by a link to the one that is loaded", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  mock_openmp(f$bundled, f$loaded)
  expect_message(linked <- spacyr:::resolve_openmp_conflict("python"),
                 "replaced by a link")
  expect_true(linked)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$bundled), "R's runtime")
  expect_identical(readLines(f$backup), "torch's runtime")
  expect_false(file.exists(f$lock))
  expect_false(file.exists(paste0(f$bundled, ".spacyr-link")))

  # once linked, there is nothing more to do
  expect_silent(linked <- spacyr:::resolve_openmp_conflict("python"))
  expect_false(linked)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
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

  # a link that cannot be loaded ends no session: where spacyr may not
  # change the environment, it is left alone, without an error
  file.rename(f$bundled, f$backup)
  file.symlink(gone, f$bundled)
  mock_openmp(f$bundled, f$loaded, managed = FALSE)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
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
                      "failed a test of loading and computing with it")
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
  expect_false(file.exists(f$lock))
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
  expect_error(spacyr:::resolve_openmp_conflict("python"), "cannot be written to")
  err <- expect_error(spacyr:::openmp_link(f$bundled, f$loaded), "could not be replaced")
  expect_match(conditionMessage(err), "mv '", fixed = TRUE)
  expect_false(grepl("ln -sf", conditionMessage(err), fixed = TRUE))
  Sys.chmod(dirname(f$bundled), "0755")
  expect_true(untouched(f))
})

test_that("a step of the replacement that fails leaves torch's own runtime", {
  skip_without_links()
  f <- openmp_fixture()
  # the link cannot be put in place where a directory is in its way
  in_the_way <- paste0(f$bundled, ".spacyr-link")
  dir.create(in_the_way)
  writeLines("in the way", file.path(in_the_way, "file"))
  expect_error(spacyr:::openmp_link(f$bundled, f$loaded), "could not be replaced")
  expect_false(spacyr:::is_link(f$bundled))
  expect_identical(readLines(f$bundled), "torch's runtime")
  expect_false(file.exists(f$backup))
})

test_that("only one process at a time changes the runtime", {
  skip_without_links()
  f <- openmp_fixture()
  lock <- spacyr:::openmp_lock(f$bundled)
  expect_identical(lock, f$lock)
  expect_true(dir.exists(lock))
  # another process waits, and gives up after a while
  started <- Sys.time()
  expect_error(spacyr:::openmp_lock(f$bundled, wait = 0.6),
               "Another process has been changing")
  expect_gt(as.numeric(difftime(Sys.time(), started, units = "secs")), 0.5)
  # a lock left by a process that ended is taken over
  Sys.setFileTime(lock, Sys.time() - 3600)
  expect_identical(spacyr:::openmp_lock(f$bundled, wait = 0.6, stale = 900), lock)
  unlink(lock, recursive = TRUE)
})

test_that("a change that another process made while waiting is accepted", {
  skip_without_links()
  f <- openmp_fixture()
  local_fix(NULL)
  mock_openmp(f$bundled, f$loaded,
              check = function(python, ...) stop("torch must not be tested again"))
  # the other process finishes its change just before this one gets the lock
  real_lock <- spacyr:::openmp_lock
  real_link <- spacyr:::openmp_link
  local_mocked_bindings(
    openmp_lock = function(bundled, ...) {
      real_link(bundled, f$loaded)
      real_lock(bundled, ...)
    },
    openmp_link = function(...) stop("the runtime must not be linked again"),
    .package = "spacyr")
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")
  expect_false(file.exists(f$lock))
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
