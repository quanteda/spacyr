# TEMPORARY diagnostics for the Windows install failure; removed before merge
show <- function(label, expr) {
  cat("\n=== ", label, " ===\n", sep = "")
  r <- tryCatch(expr, error = function(e) paste("ERROR:", conditionMessage(e)))
  print(r)
  flush(stdout())
  invisible(r)
}
steps <- function(version, envname) {
  req <- show(paste("requirement for", version), spacyr:::spacy_python_requirement(version))
  show("starters, no constraint", reticulate::virtualenv_starter(all = TRUE))
  if (!is.null(req) && !startsWith(req, "ERROR"))
    show(paste("starters for", req), reticulate::virtualenv_starter(req, all = TRUE))
  t <- try(reticulate::virtualenv_create(envname, version = req), silent = TRUE)
  cat("\n=== first virtualenv_create ===\n"); print(t)
  show("env python", spacyr:::virtualenv_python_version(envname))
  show("exists", reticulate::virtualenv_exists(envname))
  if (inherits(t, "try-error")) {
    v <- show("install_python(list = TRUE), three-part, tail",
              tail(grep("^[0-9]+\\.[0-9]+\\.[0-9]+$", reticulate::install_python(list = TRUE), value = TRUE), 30))
    if (!is.null(req)) {
      ok <- vapply(v, spacyr:::python_satisfies, logical(1), requirement = req)
      show("fallback would install", as.character(max(numeric_version(v[ok]))))
    }
  }
}

show("session", R.version.string)
show("reticulate", packageVersion("reticulate"))
show("env", Sys.getenv(c("RETICULATE_VIRTUALENV_STARTER", "RUNNER_TOOL_CACHE", "RETICULATE_PYTHON", "SPACY_PYTHON")))
show("which", Sys.which(c("python", "python3", "pyenv", "uv")))
show("tool cache", list.files(file.path(Sys.getenv("RUNNER_TOOL_CACHE"), "Python"), recursive = FALSE))
show("raw PyPI 3.8.13", {
  x <- readLines("https://pypi.org/pypi/spacy/3.8.13/json", warn = FALSE)
  c(lines = length(x), chars = sum(nchar(x)))
})
show("raw PyPI latest", {
  x <- readLines("https://pypi.org/pypi/spacy/json", warn = FALSE)
  c(lines = length(x), chars = sum(nchar(x)))
})

cat("\n\n######## clean session, latest ########\n")
steps("latest", file.path(tempdir(), "diag-latest"))

cat("\n\n######## as in the tests: spacy_install(), initialize ########\n")
show("spacy_install()", spacyr::spacy_install(ask = FALSE))
show("default env python", spacyr:::virtualenv_python_version("r-spacyr"))
show("spacy_initialize()", spacyr::spacy_initialize())
show("py_config", reticulate::py_config()$python)

cat("\n\n######## after initialising, 3.8.13 ########\n")
show("raw PyPI 3.8.13 again", {
  x <- readLines("https://pypi.org/pypi/spacy/3.8.13/json", warn = FALSE)
  c(lines = length(x), chars = sum(nchar(x)))
})
steps("3.8.13", tempfile(pattern = "test-env"))
