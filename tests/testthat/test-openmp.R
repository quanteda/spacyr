context("OpenMP runtimes on macOS")

# These tests need no Python: the two functions of the Python module and the
# import of torch in a process of its own are replaced.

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
  list(bundled = bundled, loaded = loaded, backup = paste0(bundled, ".orig"))
}

mock_openmp <- function(bundled, loaded, torch_imported = FALSE,
                        imports_torch = function(python) TRUE,
                        env = parent.frame()) {
  module <- list(torch_runtime = function() bundled,
                 loaded_runtimes = function() as.list(loaded),
                 torch_imported = function() torch_imported)
  local_mocked_bindings(load_spacyr_module = function(name) module,
                        imports_torch = imports_torch,
                        .package = "spacyr", .env = env)
}

skip_without_links <- function() {
  skip_on_os("windows")
}

test_that("torch's runtime is replaced by a link to the one that is loaded", {
  skip_without_links()
  f <- openmp_fixture()
  mock_openmp(f$bundled, f$loaded)
  expect_message(linked <- spacyr:::resolve_openmp_conflict("python"),
                 "replaced by a link")
  expect_true(linked)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$bundled), "R's runtime")
  expect_identical(readLines(f$backup), "torch's runtime")

  # once linked, there is nothing more to do
  expect_silent(linked <- spacyr:::resolve_openmp_conflict("python"))
  expect_false(linked)
  expect_identical(Sys.readlink(f$bundled), f$loaded)
})

test_that("nothing is changed without two runtimes", {
  skip_without_links()
  f <- openmp_fixture()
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
  expect_false(spacyr:::is_link(f$bundled))
  expect_false(file.exists(f$backup))
})

test_that("a runtime that came back with a new torch is linked again", {
  skip_without_links()
  f <- openmp_fixture()
  writeLines("an earlier torch's runtime", f$backup)
  mock_openmp(f$bundled, f$loaded)
  expect_message(spacyr:::resolve_openmp_conflict("python"), "replaced by a link")
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")
})

test_that("a link without its target is linked again, or torch's own put back", {
  skip_without_links()
  f <- openmp_fixture()
  file.rename(f$bundled, f$backup)
  file.symlink(file.path(dirname(f$loaded), "gone", "libomp.dylib"), f$bundled)
  expect_false(file.exists(f$bundled))
  mock_openmp(f$bundled, f$loaded)
  expect_message(spacyr:::resolve_openmp_conflict("python"), "replaced by a link")
  expect_identical(Sys.readlink(f$bundled), f$loaded)
  expect_identical(readLines(f$backup), "torch's runtime")

  # with no runtime loaded, torch gets its own back
  file.remove(f$bundled)
  file.symlink(file.path(dirname(f$loaded), "gone", "libomp.dylib"), f$bundled)
  mock_openmp(f$bundled, character())
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_false(spacyr:::is_link(f$bundled))
  expect_identical(readLines(f$bundled), "torch's runtime")
  expect_false(file.exists(f$backup))
})

test_that("torch's runtime is put back when torch does not work with R's", {
  skip_without_links()
  f <- openmp_fixture()
  # torch imports with its own runtime only
  mock_openmp(f$bundled, f$loaded,
              imports_torch = function(python) !spacyr:::is_link(f$bundled))
  expect_error(spacyr:::resolve_openmp_conflict("python"),
               "does not work with R's")
  expect_false(spacyr:::is_link(f$bundled))
  expect_identical(readLines(f$bundled), "torch's runtime")
  expect_false(file.exists(f$backup))

  # a torch that cannot be imported at all loads no runtime: no error
  mock_openmp(f$bundled, f$loaded, imports_torch = function(python) FALSE)
  expect_silent(expect_false(spacyr:::resolve_openmp_conflict("python")))
  expect_identical(readLines(f$bundled), "torch's runtime")
})

test_that("a runtime that cannot be replaced is an error", {
  skip_without_links()
  skip_on_cran()
  f <- openmp_fixture()
  mock_openmp(f$bundled, f$loaded)
  Sys.chmod(dirname(f$bundled), "0555")
  # added to, not replacing, the exit handler that undoes the mock
  on.exit(Sys.chmod(dirname(f$bundled), "0755"), add = TRUE)
  skip_if(file.access(dirname(f$bundled), 2) == 0, "directory is writable")
  expect_error(suppressWarnings(spacyr:::resolve_openmp_conflict("python")),
               "could not be replaced")
  expect_identical(readLines(f$bundled), "torch's runtime")
})

test_that("R's runtime is linked by the path that does not name R's version", {
  skip_without_links()
  f <- openmp_fixture()
  versioned <- file.path(dirname(f$loaded), "versioned.dylib")
  file.symlink(f$loaded, versioned)
  expect_identical(spacyr:::openmp_link_target(f$loaded, r_runtime = versioned),
                   versioned)
  expect_identical(spacyr:::openmp_link_target(f$bundled, r_runtime = versioned),
                   f$bundled)
  expect_identical(
    spacyr:::openmp_link_target(f$loaded, r_runtime = file.path(tempdir(), "none")),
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
    expect_true(all(spacyr:::same_file(loaded, bundled)))
})
