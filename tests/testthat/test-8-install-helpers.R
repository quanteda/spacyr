context("installation helpers")

test_that("python_satisfies() handles PyPI requirement strings", {
  req <- "<3.16,>=3.10"
  expect_false(spacyr:::python_satisfies("3.9.6", req))
  expect_true(spacyr:::python_satisfies("3.10.0", req))
  expect_true(spacyr:::python_satisfies("3.12.10", req))
  expect_true(spacyr:::python_satisfies("3.15.2", req))
  expect_false(spacyr:::python_satisfies("3.16.0", req))
  expect_true(spacyr:::python_satisfies("3.12.1", ">=2.7,!=3.0.*,!=3.1.*"))
  expect_false(spacyr:::python_satisfies("3.1.2", ">=2.7,!=3.0.*,!=3.1.*"))
  expect_false(spacyr:::python_satisfies("3.11.0", "~=3.10.0"))
  expect_true(spacyr:::python_satisfies("3.12.1", ""))
})

test_that("the Python requirement is read from PyPI metadata after non-ASCII text", {
  # as on PyPI, the description precedes the requirement and contains emoji,
  # which shift character positions in regexpr() on Windows
  json <- paste0('{"info":{"description":"spaCy \U0001F4AB \U0001F680 café ',
                 '✨ \U0001F30C","requires_python":"<3.15,>=3.9",',
                 '"summary":"Industrial-strength NLP"},',
                 '"urls":[{"requires_python":">=3.6"}]}')
  expect_identical(spacyr:::parse_requires_python(json), "<3.15,>=3.9")
  # readLines() returns the text without an encoding mark
  unmarked <- enc2native(json)
  Encoding(unmarked) <- "unknown"
  expect_identical(spacyr:::parse_requires_python(unmarked), "<3.15,>=3.9")

  expect_identical(
    spacyr:::parse_requires_python('{"info":{"requires_python": ">=3.9, <3.15"}}'),
    ">=3.9,<3.15")
  expect_identical(
    spacyr:::parse_requires_python('{"info":{"requires_python":">=2.7,!=3.0.*,~=3.6"}}'),
    ">=2.7,!=3.0.*,~=3.6")
})

test_that("unusable Python requirements in PyPI metadata are treated as unknown", {
  expect_null(spacyr:::parse_requires_python('{"info":{"name":"spacy"}}'))
  expect_null(spacyr:::parse_requires_python('{"info":{"requires_python":null}}'))
  expect_null(spacyr:::parse_requires_python('{"info":{"requires_python":""}}'))
  # text that is not a set of version specifiers, as a shifted match gave
  expect_null(spacyr:::parse_requires_python(
    '{"info":{"requires_python":".9\\",\\"summary\\":\\"Industrial-stren"}}'))
  expect_null(spacyr:::parse_requires_python('{"info":{"requires_python":"3.9"}}'))
  expect_null(spacyr:::parse_requires_python('{"info":{"requires_python":">=3.9,"}}'))

  expect_true(spacyr:::valid_python_requirement("<3.16,>=3.10"))
  expect_false(spacyr:::valid_python_requirement(".10\",\"summary\":\"Industrial-stren"))
  expect_false(spacyr:::valid_python_requirement(NA_character_))
  expect_false(spacyr:::valid_python_requirement(character()))
})

test_that("the fallback installs a Python allowed by the parsed requirement", {
  asked <- NULL
  local_mocked_bindings(
    install_python = function(version = "3.12:latest", list = FALSE) {
      if (list) return(c("3.12.10", "3.14.10", "3.15.2"))
      asked <<- version
      version
    },
    .package = "reticulate"
  )
  json <- paste0('{"info":{"description":"\U0001F4AB\U0001F680",',
                 '"requires_python":"<3.15,>=3.9","summary":"x"}}')
  req <- spacyr:::parse_requires_python(json)
  expect_identical(spacyr:::install_spacy_python(req), "3.14.10")
  expect_identical(asked, "3.14.10")
})

test_that("spaCy metadata is looked up for unpinned versions and exact pins", {
  expect_identical(spacyr:::spacy_pkg_spec("latest"), "spacy")
  expect_identical(spacyr:::spacy_pkg_spec("3.8.13"), "spacy==3.8.13")
  expect_identical(spacyr:::spacy_pkg_spec("v3.8.13"), "spacy==3.8.13")
  expect_identical(spacyr:::spacy_pkg_spec("apple"), "spacy[apple]")
  expect_identical(spacyr:::spacy_pkg_spec(">=3.7"), "spacy>=3.7")
  expect_null(spacyr:::spacy_pkg_version(">=3.8.13,<3.8.18"))
  expect_identical(spacyr:::spacy_pkg_version("==3.8.13"), "3.8.13")
  expect_identical(spacyr:::spacy_pypi_url("apple"),
                   "https://pypi.org/pypi/spacy/json")
  expect_identical(spacyr:::spacy_pypi_url("[apple]==3.8.13"),
                   "https://pypi.org/pypi/spacy/3.8.13/json")
  expect_null(spacyr:::spacy_pypi_url(">=3.8.13,<3.8.18"))
  expect_null(spacyr:::spacy_pypi_url("==3.8.*"))
})

test_that("spaCy versions before 3 are rejected", {
  expect_error(spacyr:::spacy_pkg_spec("2.3.9"), "requires spaCy 3.0.0 or later")
  expect_error(spacyr:::spacy_pkg_spec("v2.3.9"), "version 2.3.9 cannot be installed")
  expect_identical(spacyr:::spacy_pkg_spec("3.0.0"), "spacy==3.0.0")
  expect_error(spacyr:::check_spacy_version("2.3.9"), "Use `spacy_upgrade\\(\\)`")
  expect_identical(spacyr:::check_spacy_version("3.8.18"), "3.8.18")
  expect_identical(spacyr:::check_spacy_version("10.0.0"), "10.0.0")
})

test_that("pip-style specs are checked against the minimum spaCy version", {
  # pins, with and without extras
  for (v in c("==2.3.9", "===2.3.9", "== 2.3.9", "[cuda102]==2.3.9", "==2.*", "~=2.9"))
    expect_error(spacyr:::spacy_pkg_spec(v), "allows no such version", info = v)
  expect_identical(spacyr:::spacy_pkg_spec("==3.8.13"), "spacy==3.8.13")
  expect_identical(spacyr:::spacy_pkg_spec("[cuda102]==3.2.0"), "spacy[cuda102]==3.2.0")
  expect_identical(spacyr:::spacy_pkg_version("[cuda102]==3.2.0"), "3.2.0")
  expect_identical(spacyr:::spacy_pkg_spec("==3.*"), "spacy==3.*")
  expect_identical(spacyr:::spacy_pkg_spec("~=3.7"), "spacy~=3.7")
  # ranges that exclude spaCy 3
  for (v in c("<3", "<3.0.0", "<=2.3.9", ">=2,<3"))
    expect_error(spacyr:::spacy_pkg_spec(v), "allows no such version", info = v)
  # ranges without their own lower bound at 3 or above get one
  expect_identical(spacyr:::spacy_pkg_spec("<3.8"), "spacy<3.8,>=3.0.0")
  expect_identical(spacyr:::spacy_pkg_spec("<4,>=2"), "spacy<4,>=2,>=3.0.0")
  expect_identical(spacyr:::spacy_pkg_spec(">2.9"), "spacy>2.9,>=3.0.0")
  expect_identical(spacyr:::spacy_pkg_spec("!=3.1.0"), "spacy!=3.1.0,>=3.0.0")
  # a requirement that is not valid for pip is passed on unchanged, so that
  # pip's error shows what was given
  expect_identical(spacyr:::spacy_pkg_spec("1.10.1a"), "spacy1.10.1a")
  expect_identical(spacyr:::spacy_pkg_spec("[cuda102]3.2"), "spacy[cuda102]3.2")
  expect_identical(spacyr:::spacy_pkg_spec("[apple]<3.8"), "spacy[apple]<3.8,>=3.0.0")
  expect_identical(spacyr:::spacy_pkg_spec(">=3.7,<3.8"), "spacy>=3.7,<3.8")
  expect_null(spacyr:::spacy_pypi_url("<3.8"))
})

test_that("parenthesized pip-style specs are normalized before checking", {
  expect_identical(spacyr:::spacy_pkg_spec("(>=3.7,<3.8)"), "spacy>=3.7,<3.8")
  expect_identical(spacyr:::spacy_pkg_spec(" ( >=3.7, <3.8 ) "), "spacy>=3.7, <3.8")
  expect_identical(spacyr:::spacy_pkg_spec("(<3.8)"), "spacy<3.8,>=3.0.0")
  expect_identical(spacyr:::spacy_pkg_spec("[cuda102](>=3.7,<3.8)"),
                   "spacy[cuda102]>=3.7,<3.8")
  expect_identical(spacyr:::spacy_pkg_spec("(==3.8.13)"), "spacy==3.8.13")
  expect_identical(spacyr:::spacy_pkg_version("(==3.8.13)"), "3.8.13")
  expect_identical(spacyr:::spacy_pkg_spec("[cuda102] (==3.2.0)"), "spacy[cuda102]==3.2.0")
  for (v in c("(<3)", "(==2.3.9)", "[cuda102](==2.3.9)"))
    expect_error(spacyr:::spacy_pkg_spec(v), "allows no such version", info = v)
})

test_that("spacy_install() stops before installing an unsupported version", {
  local_mocked_bindings(
    virtualenv_exists = function(...) stop("should not be reached"),
    py_install = function(...) stop("should not be reached"),
    .package = "reticulate")
  for (v in c("==2.3.9", "[cuda102]==2.3.9", "<3"))
    expect_error(spacy_install(version = v, ask = FALSE),
                 "requires spaCy 3.0.0 or later", info = v)
})

test_that("the fallback installs a compatible stable Python release", {
  local_mocked_bindings(
    install_python = function(version = "3.9:latest", list = FALSE) {
      if (list) return(c("3.9.25", "3.12.9", "3.12.10", "3.13.0rc1", "3.14.0"))
      version
    },
    .package = "reticulate"
  )
  expect_identical(spacyr:::install_spacy_python(">=3.10,<3.14"), "3.12.10")
  expect_error(spacyr:::install_spacy_python(">=3.15"), "No Python version available")
})

test_that("check_env_python() stops for an unsupported Python", {
  local_mocked_bindings(virtualenv_python_version = function(envname) "3.9.6",
                        .package = "spacyr")
  expect_error(spacyr:::check_env_python("r-spacyr", "<3.16,>=3.10"),
               "uses Python 3.9.6.*spacy_uninstall")
  expect_true(spacyr:::check_env_python("r-spacyr", NULL))

  local_mocked_bindings(virtualenv_python_version = function(envname) "3.12.1",
                        .package = "spacyr")
  expect_true(spacyr:::check_env_python("r-spacyr", "<3.16,>=3.10"))

  local_mocked_bindings(virtualenv_python_version = function(envname) NA_character_,
                        .package = "spacyr")
  expect_true(spacyr:::check_env_python("r-spacyr", "<3.16,>=3.10"))
})

test_that("spacy_is_installed() is FALSE for a missing environment", {
  old <- Sys.getenv(c("RETICULATE_PYTHON", "SPACY_PYTHON"), unset = NA)
  on.exit({
    for (v in names(old)) {
      if (is.na(old[[v]])) Sys.unsetenv(v) else do.call(Sys.setenv, as.list(old[v]))
    }
  })
  Sys.unsetenv("RETICULATE_PYTHON")
  Sys.setenv(SPACY_PYTHON = file.path(tempdir(), "no-such-spacyr-env"))
  expect_false(spacy_is_installed())
  expect_false(spacy_is_installed("en_core_web_sm"))
})

test_that("spacy_is_installed() respects the Python already bound to reticulate", {
  old <- Sys.getenv("RETICULATE_PYTHON", unset = NA)
  on.exit(if (is.na(old)) Sys.unsetenv("RETICULATE_PYTHON")
          else Sys.setenv(RETICULATE_PYTHON = old))
  Sys.unsetenv("RETICULATE_PYTHON")

  configured_env <- file.path(tempdir(), "spacy-env")
  active_env <- file.path(tempdir(), "other-env")
  local_mocked_bindings(
    virtualenv_exists = function(envname) TRUE,
    virtualenv_python = function(envname) file.path(configured_env, "bin", "python"),
    py_available = function(initialize) {
      expect_false(initialize)
      TRUE
    },
    py_config = function() list(prefix = active_env),
    .package = "reticulate"
  )
  local_mocked_bindings(py_check_installed = function(x) TRUE, .package = "spacyr")

  expect_false(spacy_is_installed())
  active_env <- configured_env
  expect_true(spacy_is_installed())
})

test_that("spacy_installed() is deprecated, and gives the result of spacy_is_installed()", {
  seen <- NULL
  local_mocked_bindings(
    spacy_is_installed = function(lang_models = NULL) {
      seen <<- lang_models
      TRUE
    },
    .package = "spacyr"
  )
  expect_warning(res <- spacy_installed("en_core_web_sm"),
                 class = "spacyr_deprecated")
  expect_true(res)
  expect_identical(seen, "en_core_web_sm")
  expect_warning(spacy_installed(), "Use `spacy_is_installed\\(\\)` instead")
})

test_that("model downloads are tried again after a failure", {
  waits <- numeric(0)
  statuses <- c(1L, 1L, 0L)
  calls <- 0
  local_mocked_bindings(
    run_python = function(bin, args) {
      calls <<- calls + 1
      statuses[calls]
    },
    pause = function(seconds) waits <<- c(waits, seconds),
    .package = "spacyr"
  )
  expect_message(
    expect_identical(spacyr:::download_with_retries("python", c("-m", "spacy", "download", "xx"), "xx"),
                     0L),
    "Downloading xx failed; trying again in 30 seconds")
  expect_identical(calls, 3)
  expect_identical(waits, c(10, 30))

  # a first success needs no retry
  calls <- 0
  waits <- numeric(0)
  statuses <- 0L
  expect_silent(spacyr:::download_with_retries("python", "x", "xx"))
  expect_identical(calls, 1)
  expect_identical(waits, numeric(0))

  # every attempt failing gives a warning and the last status
  calls <- 0
  statuses <- c(1L, 1L, 2L)
  expect_warning(
    suppressMessages(expect_identical(
      spacyr:::download_with_retries("python", "x", "xx"), 2L)),
    "Downloading xx failed after 3 attempts")
  expect_identical(calls, 3)
})
