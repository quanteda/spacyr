context("test spacy_initialize")
source("utils.R")

test_that("spacy_initialize works as expected", {
  skip_on_cran()
  skip_on_os("solaris")
  suppressWarnings(spacy_install()) # is skipped if installed anyway
  
  expect_message(spacy_initialize(),
                 "successfully")

  expect_no_condition(spacy_finalize())
  
  expect_error(spacy_finalize(),
               "Nothing to finalize")
})

test_that("spacy_initialize max_length works", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)

  for (bad in list(-1, 0, 1.5, Inf, NA_real_, 2^31, "a", c(1e6, 2e6))) {
    expect_error(spacy_initialize(max_length = bad), "max_length")
  }
  expect_null(getOption("spacy_initialized"))

  expect_message(spacy_initialize(max_length = 2e6), "successfully")
  long_txt <- strrep("word ", 210000) # 1,050,000 characters
  expect_length(spacy_tokenize(long_txt)[[1]], 210000)
  spacy_finalize()

  expect_message(spacy_initialize(), "successfully")
  expect_error(spacy_tokenize(long_txt), "E088")
  spacy_finalize()
})

test_that("spacy_initialize split_hyphens works", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)

  for (bad in list(NA, "no", c(TRUE, FALSE), 0)) {
    expect_error(spacy_initialize(split_hyphens = bad), "split_hyphens")
  }
  expect_null(getOption("spacy_initialized"))

  txt <- "An eye-opening, well-known X-ray: 3-4 days - or e-mail -me, x--y today."
  expect_message(spacy_initialize(), "successfully")
  split <- spacy_tokenize(txt)[[1]]
  expect_true(all(c("eye", "-", "opening", "well", "known") %in% split))
  spacy_finalize()

  expect_message(spacy_initialize(split_hyphens = FALSE), "successfully")
  kept <- spacy_tokenize(txt)[[1]]
  expect_identical(
    kept,
    c("An", "eye-opening", ",", "well-known", "X-ray", ":", "3", "-", "4",
      "days", "-", "or", "e-mail", "-me", ",", "x", "--", "y", "today", ".")
  )
  parsed <- spacy_parse(txt, entity = FALSE)
  expect_identical(parsed$token, kept)
  # phrases of the entity ruler are tokenized in the same way
  spacy_finalize()
  expect_message(
    spacy_initialize(split_hyphens = FALSE,
                     entity_patterns = c(PRODUCT = "X-ray machine")),
    "successfully")
  ents <- spacy_extract_entity("The X-ray machine broke.")
  expect_identical(ents$text, "X-ray machine")
  spacy_finalize()

  # the check of the tokenizer does not depend on nlp.max_length
  expect_message(spacy_initialize(max_length = 4, split_hyphens = FALSE),
                 "successfully")
  spacy_finalize()

  # the default tokenizer is unchanged by a later initialization
  expect_message(spacy_initialize(), "successfully")
  expect_identical(spacy_tokenize(txt)[[1]], split)
  spacy_finalize()
})

# save a pipeline built in Python to a temporary directory, and return its path
save_hyphen_pipeline <- function(nlp) {
  path <- tempfile("pipeline")
  dir.create(path)
  nlp$to_disk(path)
  path
}

test_that("split_hyphens keeps the other boundaries of a rule", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  try_spacy_initialize()
  spacy_finalize()
  # Polish splits at any hyphen with one infix rule
  spacy <- reticulate::import("spacy")
  path <- save_hyphen_pipeline(spacy$blank("pl"))
  on.exit(unlink(path, recursive = TRUE))
  txt <- "biało-czerwony X-1 3-4 a--b słowo- koniec"
  expect_message(spacy_initialize(path), "successfully")
  split <- spacy_tokenize(txt)[[1]]
  expect_true(all(c("biało", "-", "czerwony", "X", "1") %in% split))
  spacy_finalize()
  expect_silent(suppressMessages(spacy_initialize(path, split_hyphens = FALSE)))
  expect_identical(
    spacy_tokenize(txt)[[1]],
    c("biało-czerwony", "X-1", "3", "-", "4", "a", "-", "-", "b",
      "słowo", "-", "koniec")
  )
  spacy_finalize()
})

test_that("split_hyphens warns about phrases of a saved ruler", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  try_spacy_initialize()
  spacy_finalize()
  spacy <- reticulate::import("spacy")
  nlp <- spacy$load("en_core_web_sm", exclude = list("ner"))
  ruler <- nlp$add_pipe("entity_ruler")
  ruler$add_patterns(list(list(label = "PRODUCT", pattern = "X-ray machine")))
  path <- save_hyphen_pipeline(nlp)
  on.exit(unlink(path, recursive = TRUE))
  rm(nlp, ruler)

  expect_silent(suppressMessages(spacy_initialize(path)))
  expect_identical(spacy_extract_entity("The X-ray machine broke.")$text,
                   "X-ray machine")
  spacy_finalize()
  expect_warning(
    suppressMessages(spacy_initialize(path, split_hyphens = FALSE)),
    "Phrase patterns of 'entity_ruler' may not match")
  spacy_finalize()

  # no warning when the tokenizer is not changed, as for German
  path_de <- save_hyphen_pipeline(local({
    nlp <- spacy$blank("de")
    nlp$add_pipe("entity_ruler")$add_patterns(
      list(list(label = "ORG", pattern = "Rot-Kreuz")))
    nlp
  }))
  on.exit(unlink(path_de, recursive = TRUE), add = TRUE)
  expect_silent(suppressMessages(spacy_initialize(path_de, split_hyphens = FALSE)))
  spacy_finalize()
})

test_that("split_hyphens leaves a custom infix callback alone", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  try_spacy_initialize()
  spacy_finalize()
  bridge <- spacyr:::load_spacyr_module()
  spacy <- reticulate::import("spacy")
  main <- reticulate::py_run_string("
class HyphenSplitter:
    def __init__(self, rx = '-'):
        import re
        self.rx = re.compile(rx)
    def finditer(self, text):
        return self.rx.finditer(text)
", local = TRUE)
  nlp <- spacy$blank("en")
  nlp$tokenizer$infix_finditer <- main$HyphenSplitter()$finditer
  res <- bridge$keep_hyphens(nlp)
  expect_false(res$changed)
  expect_true(res$splits)

  # callbacks that split only one direction of a letter and a digit
  for (rx in c("(?<=[0-9])-(?=[a-z])", "(?<=[a-z])-(?=[0-9])")) {
    nlp <- spacy$blank("en")
    nlp$tokenizer$infix_finditer <- main$HyphenSplitter(rx)$finditer
    res <- bridge$keep_hyphens(nlp)
    expect_false(res$changed, label = rx)
    expect_true(res$splits, label = rx)
  }
})

test_that("spacy_is_installed() reports an installed spaCy and models", {
  skip_on_cran()
  skip_on_os("solaris")
  skip_if_not(spacy_is_installed(), "spaCy not installed")

  expect_true(spacy_is_installed("en_core_web_sm"))
  expect_false(spacy_is_installed("xx_no_such_model_sm"))
})

test_that("spacy_initialize gives a helpful error for a missing model", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)

  expect_error(spacy_initialize(model = "xx_no_such_model_sm"),
               "spacy_download_langmodel\\(\"xx_no_such_model_sm\"\\)")
  expect_message(spacy_initialize(), "successfully")
  spacy_finalize()
})

test_that("spacy_initialize turns off tokenizers parallelism unless set (#233)", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  old <- Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA)
  on.exit({
    if (is.na(old)) Sys.unsetenv("TOKENIZERS_PARALLELISM")
    else Sys.setenv(TOKENIZERS_PARALLELISM = old)
    try(spacy_finalize(), silent = TRUE)
  })
  py_value <- function()
    reticulate::import("os")$environ$get("TOKENIZERS_PARALLELISM")

  Sys.unsetenv("TOKENIZERS_PARALLELISM")
  try_spacy_initialize()
  expect_identical(Sys.getenv("TOKENIZERS_PARALLELISM"), "false")
  expect_identical(py_value(), "false")
  spacy_finalize()

  # a value set by the user is kept, also when Python has already started
  Sys.setenv(TOKENIZERS_PARALLELISM = "true")
  try_spacy_initialize()
  expect_identical(Sys.getenv("TOKENIZERS_PARALLELISM"), "true")
  expect_identical(py_value(), "true")
  spacy_finalize()
})

test_that("spacy_initialize keeps an empty TOKENIZERS_PARALLELISM (#233)", {
  skip_on_cran()
  skip_on_os("solaris")
  skip_if_not(empty_env_supported(),
              "R cannot set an empty environment variable here")
  try(spacy_finalize(), silent = TRUE)
  old <- Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA)
  on.exit({
    if (is.na(old)) Sys.unsetenv("TOKENIZERS_PARALLELISM")
    else Sys.setenv(TOKENIZERS_PARALLELISM = old)
    try(spacy_finalize(), silent = TRUE)
  })
  # an empty value is the user's too, and tokenizers reads it as false
  Sys.setenv(TOKENIZERS_PARALLELISM = "")
  try_spacy_initialize()
  expect_identical(Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA), "")
  expect_identical(
    reticulate::import("os")$environ$get("TOKENIZERS_PARALLELISM"), "")
  spacy_finalize()
})

test_that("a failed spacy_initialize restores TOKENIZERS_PARALLELISM (#233)", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  old <- Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA)
  on.exit({
    if (is.na(old)) Sys.unsetenv("TOKENIZERS_PARALLELISM")
    else Sys.setenv(TOKENIZERS_PARALLELISM = old)
  })
  py_value <- function()
    reticulate::import("os")$environ$get("TOKENIZERS_PARALLELISM")

  # Python keeps its own copy of the environment, so set it there too
  set_both <- function(value) {
    os <- reticulate::import("os")
    if (is.na(value)) {
      Sys.unsetenv("TOKENIZERS_PARALLELISM")
      os$environ$pop("TOKENIZERS_PARALLELISM", NULL)
    } else {
      Sys.setenv(TOKENIZERS_PARALLELISM = value)
      os$environ$`__setitem__`("TOKENIZERS_PARALLELISM", value)
    }
  }

  set_both(NA)
  expect_error(spacy_initialize(model = "xx_no_such_model"), "not installed")
  expect_true(is.na(Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA)))
  expect_null(py_value())

  set_both("true")
  expect_error(spacy_initialize(model = "xx_no_such_model"), "not installed")
  expect_identical(Sys.getenv("TOKENIZERS_PARALLELISM"), "true")
  expect_identical(py_value(), "true")

  # R and Python can hold different values: each gets its own back
  Sys.unsetenv("TOKENIZERS_PARALLELISM")
  expect_error(spacy_initialize(model = "xx_no_such_model"), "not installed")
  expect_true(is.na(Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA)))
  expect_identical(py_value(), "true")

  if (empty_env_supported()) {
    set_both("")
    expect_error(spacy_initialize(model = "xx_no_such_model"), "not installed")
    expect_identical(Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA), "")
    expect_identical(py_value(), "")
  }
  expect_null(getOption("spacy_initialized"))
})

test_that("spacyr leaves no variables in Python's __main__", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  try_spacy_initialize()
  main_names <- function() names(reticulate::import_main(convert = FALSE))
  before <- main_names()
  txt <- c(d2 = "The European Central Bank is in Frankfurt.", d1 = "One more.")
  spacy_parse(txt, dependency = TRUE, nounphrase = TRUE)
  spacy_tokenize(txt, remove_punct = TRUE)
  spacy_tokenize(txt, what = "sentence")
  spacy_extract_entity(txt)
  spacy_extract_nounphrases(txt, output = "list")
  expect_identical(setdiff(main_names(), before), character())
  expect_false(any(c("nlp", "spobj", "texts", "spacyr") %in% main_names()))
  spacy_finalize()
})

test_that("spacy_initialize ignores a cached module with the same name", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  try_spacy_initialize()
  spacy_finalize()
  # a module of the same name from elsewhere, e.g. another copy of spacyr
  sys <- reticulate::import("sys", convert = FALSE)
  types <- reticulate::import("types")
  sys$modules$`__setitem__`("spacyr_bridge", types$ModuleType("spacyr_bridge"))
  expect_message(spacy_initialize(), "successfully")
  expect_identical(
    normalizePath(reticulate::py_to_r(spacyr:::spacyr_env$module$`__file__`)),
    normalizePath(system.file("python", "spacyr_bridge.py", package = "spacyr")))
  expect_identical(nrow(spacy_parse("One two.")), 3L)
  spacy_finalize()
})

test_that("loading a model hides only the deprecation warning of torch.jit.script", {
  skip_on_cran()
  skip_on_os("solaris")
  try(spacy_finalize(), silent = TRUE)
  try_spacy_initialize()
  comp <- reticulate::import_from_path("spacyr_test_components",
                                       path = test_path("python"))
  all_three <- c(comp$TORCHSCRIPT_DEPRECATED, comp$TORCHSCRIPT_UNSUPPORTED,
                 comp$OTHER_WARNING)
  recorder <- comp$WarningRecorder()
  recording <- FALSE
  path <- tempfile("spacyr-warner")
  on.exit({
    if (recording) recorder$stop()
    unlink(path, recursive = TRUE)
    try(spacy_finalize(), silent = TRUE)
  })

  # a pipeline whose component gives the warnings when it is created
  recorder$start(); recording <- TRUE
  nlp <- spacyr:::spacyr_env$nlp
  nlp$add_pipe("spacyr_test_warner", last = TRUE)
  shown <- unlist(recorder$stop()); recording <- FALSE
  expect_true(all(all_three %in% shown))
  nlp$to_disk(path)
  rm(nlp)
  spacy_finalize()

  # and so when it is loaded, where the deprecation is not shown
  recorder$start(); recording <- TRUE
  expect_message(spacy_initialize(path), "successfully")
  shown <- unlist(recorder$stop()); recording <- FALSE
  expect_false(comp$TORCHSCRIPT_DEPRECATED %in% shown)
  expect_true(comp$TORCHSCRIPT_UNSUPPORTED %in% shown)
  expect_true(comp$OTHER_WARNING %in% shown)
  expect_true(spacyr:::spacyr_env$nlp$has_pipe("spacyr_test_warner"))
})
