#' Initialize spaCy
#' 
#' Initialize spaCy to call from R. 
#' 
#' @return NULL
#' @param model Language package for loading spaCy. Example: `en_core_web_sm` (English) and
#' `de_core_news_sm` (German). Default is `en_core_web_sm`. This can also be
#' the path to a model directory.
#' @param entity logical; if `FALSE` is selected, named entity recognition
#'   is turned off in spaCy. This will speed up the parsing as it will exclude
#'   `ner` from the pipeline. For details of spaCy pipeline, see
#'   <https://spacy.io/usage/processing-pipelines>.
#' @param max_length integer; the maximum number of characters in a single
#'   document that spaCy will accept (`nlp.max_length`), a whole number no
#'   larger than `.Machine$integer.max`. If `NULL` (the
#'   default), spaCy's default of 1,000,000 is used. Larger values require
#'   roughly 1GB of temporary memory per 100,000 characters for the parser
#'   and entity recogniser.
#' @param split_hyphens logical; if `TRUE` (the default), words joined by a
#'   hyphen are split as the language model's tokenizer splits them, which for
#'   English makes three tokens of "eye-opening": "eye", "-" and "opening". If
#'   `FALSE`, the tokenizer no longer splits at a single hyphen between
#'   letters, or between a letter and a digit, so that "eye-opening" stays one
#'   token, and the rest of the pipeline, such as the tagger and lemmatizer,
#'   processes it as one. Note that the default differs from that of
#'   **quanteda**'s [quanteda::tokens()], whose `split_hyphens = FALSE` keeps
#'   hyphenated words together by default. See Details.
#' @param entity_patterns rule-based entities to add to the pipeline: a
#'   `spacyr_entity_patterns` object, or anything that [as_entity_patterns()]
#'   accepts, such as a named character vector of phrases. spacyr adds
#'   spaCy's entity ruler, as `spacyr_entity_ruler`, at the end of the
#'   pipeline, after every component that sets entities; an entity ruler saved
#'   with the model stays as it is. If the model already has a component of
#'   that name, for instance because it was saved from a pipeline with rules
#'   added by spacyr, the new ruler is named `spacyr_entity_ruler_2` (or the
#'   next free number). If `NULL` (the default), the pipeline is not changed.
#' @param overwrite_entities logical; where an entity matched by
#'   `entity_patterns` overlaps one found by an earlier component, such as the
#'   model's named entity recognizer, the rule's entity is kept if `TRUE` (the
#'   default), and the earlier one if `FALSE`, so that the rules only add
#'   entities where none were found.
#' @param ... not used.
#' @details
#' With `entity_patterns`, the entities found by the rules are returned by
#' [spacy_parse()] and [spacy_extract_entity()] like any others, also when
#' `entity = FALSE`. Patterns that ask for an entity type (`ENT_TYPE`) or for
#' tokens inside an entity (`ENT_IOB`) build on the entities of earlier
#' components, such as the model's `ner` or a ruler saved with the model, so
#' they give a warning when no earlier component sets entities, for instance
#' with `entity = FALSE`. Phrases are tokenized with the pipeline's own
#' tokenizer, and those marked `case_insensitive` match the lower case form of
#' each token. A component that changes the tokens, such as spaCy's
#' `merge_entities`, can stop phrases from matching when it comes before the
#' ruler, which gives a warning.
#'
#' With `split_hyphens = FALSE`, the tokenizer still splits wherever the
#' model's tokenizer did other than at a single hyphen within a word: between
#' numbers, so that "3-4" is still three tokens ("3", "-" and "4"), where
#' **quanteda**'s `tokens(split_hyphens = FALSE)` keeps it as one; at two or
#' more hyphens, as in "a--b"; and at the start or end of a word. The models
#' were trained on text with hyphenated words split, so their tags, lemmas and
#' dependencies for a hyphenated word kept whole can differ from those for its
#' parts. Only the language's default infix rules are changed: a model saved
#' with infix rules of its own, or whose tokenizer is not spaCy's rule-based
#' one, as for Chinese and Japanese, is left as it is. A warning is given if
#' the tokenizer still splits some hyphenated words, between letters or
#' between a letter and a digit, for whatever reason. Many languages, such as German, do not split
#' them in the first place. Phrase patterns of a ruler saved with the model,
#' such as an `entity_ruler`, were tokenized when the model was saved, so
#' those containing hyphenated words may no longer match; changing the
#' tokenizer gives a warning when an active component has phrase patterns.
#' Those of `entity_patterns` are tokenized after the change.
#'
#' Phrases are matched quickly, even many thousands of them, and so are
#' patterns of a single token with a regular expression, such as dictionary
#' values with a wildcard, which spacyr combines into one regular expression
#' for each label. Other token patterns are checked one by one, and so are
#' phrases marked `case_insensitive` when the patterns also include phrases
#' that are not, which makes parsing slower when there are many of them.
#'
#' Unless the environment variable `TOKENIZERS_PARALLELISM` is already set,
#' `spacy_initialize()` sets it to `"false"`. Pipelines that use Hugging
#' Face's **tokenizers** library, such as some built with
#' **spacy-transformers**, otherwise print a warning about disabling
#' parallelism, with versions of **tokenizers** before 0.22.2, again and again
#' until R is restarted, once the R process is forked after the library has
#' been used, for instance by `parallel::mcparallel()`; saving a file in
#' RStudio has also been reported to trigger it. The setting controls the
#' library's tokenizer threads; its effect on total runtime depends on the
#' pipeline and the workload. It applies to the whole R process, Python
#' included, and stays after [spacy_finalize()]; if initialization fails, the
#' previous value is restored. A value set before calling
#' `spacy_initialize()` is kept, even an empty one, which **tokenizers** reads
#' as `"false"`. Setting `Sys.setenv(TOKENIZERS_PARALLELISM = "true")` turns
#' off the library's safeguard against deadlocks: a forked process, such as a
#' worker of `parallel::mclapply()`, or of `n_process` greater than 1 when the
#' workers are started by fork, that uses **tokenizers** after the parent has
#' used it can then hang. Leave the setting at `"false"` whenever that can
#' happen.
#'
#' PyTorch's warning that `torch.jit.script` is deprecated is not shown while
#' the model is loaded. A library that transformer pipelines such as
#' `en_core_web_trf` require calls that function, so the warning would come
#' with every such pipeline, whatever the user does. On Python 3.14 or later,
#' PyTorch warns instead that `torch.jit.script` is not supported and may
#' break, and that warning is shown: an environment with an earlier version
#' of Python avoids it.
#'
#' @section OpenMP on macOS:
#' R for macOS has its own copy of the OpenMP runtime, `libomp.dylib`, which
#' packages such as \pkg{data.table} load, and PyTorch, which transformer
#' pipelines such as `en_core_web_trf` install, bundles another. A process
#' that loads both is ended by the second, with the message
#' "OMP: Error #15", and spaCy imports PyTorch whenever it is installed, so
#' that the R session would end in `spacy_initialize()` for any language
#' model.
#'
#' To prevent this, `spacy_initialize()` can replace PyTorch's copy in the
#' Python environment, `torch/lib/libomp.dylib`, by a link to the runtime that
#' R has loaded, so that the process has only one. It says so in a message,
#' and keeps the original beside the link as `libomp.dylib.orig`. This happens
#' once for an environment, and again after PyTorch is reinstalled or updated
#' in it. PyTorch then uses R's runtime also when the environment is used
#' outside R.
#'
#' Because this changes files of the Python environment, the option
#' `spacyr.openmp.fix` says where it may be done:
#' \describe{
#'   \item{`"auto"`}{(the default) only in the virtual environment that
#'   \pkg{spacyr} manages, which [spacy_install()] creates: the one named by
#'   `SPACY_PYTHON`, by default `"r-spacyr"`. A Python chosen with
#'   `RETICULATE_PYTHON` is not changed.}
#'   \item{`"always"`}{in any Python environment, including one chosen with
#'   `RETICULATE_PYTHON`, which may be shared with other projects or managed
#'   by conda or another tool.}
#'   \item{`"never"`}{in none.}
#' }
#' Where the conflict is found and the change is not allowed,
#' `spacy_initialize()` stops with an error before spaCy is loaded, and
#' changes no file. The error gives the command for making the change
#' yourself; set `options(spacyr.openmp.fix = "always")` to let
#' \pkg{spacyr} make it.
#'
#' After making the link, `spacy_initialize()` tests PyTorch with R's runtime
#' in a separate Python process, by importing it and computing with two
#' threads, with a 180-second time limit. If the test fails, cannot be
#' started, or does not finish, PyTorch's own runtime is put back and
#' `spacy_initialize()` stops with an error, whatever the reason for the
#' failure: an error is preferable to the end of the R session. Should the
#' runtime not be put back, the error says so and how to do it.
#'
#' A passed test is recorded in the file `libomp.dylib.spacyr-verified` beside
#' the runtime, with what was tested: the link, R's runtime, PyTorch's own
#' runtime and PyTorch's libraries. While all of these are as recorded, later
#' sessions use the link without testing it again. When any of them has
#' changed, as after an update of R or of PyTorch, or when there is no record,
#' as after a test that was interrupted, the link is tested again before it is
#' used. In an environment that `spacy_initialize()` may not change, a link
#' without a record is tested in every session, and no record is written.
#'
#' R sessions that use the same environment coordinate through a lock on the
#' directory of the runtime, which the operating system releases when a
#' session ends. A session that changes or tests the runtime holds the lock
#' exclusively. Every other session shares it from before it looks at the
#' runtime until spaCy is loaded, so that the runtime cannot be changed
#' between its being checked and its being loaded; sessions that share the
#' lock do not wait for each other. The directory is locked, and not a file
#' in it, so that users of an environment that they cannot write to, such as
#' one installed for all users of a computer, take part as well. A session
#' waits up to 300 seconds for other sessions, then stops with an error. The
#' lock coordinates \pkg{spacyr} sessions only: stop them before updating
#' PyTorch with another tool.
#'
#' The replacement and its backup are staged in the same directory and
#' renamed into place, with each operation checked, and a failed replacement
#' leaves the previous runtime and backup in place. A link that has no
#' `libomp.dylib.orig` beside it, such as one made by hand, is pointed at R's
#' runtime as well; the link it was is kept as `libomp.dylib.spacyr-previous`
#' until PyTorch has passed its test, and put back if it fails. A dangling
#' link that cannot be repaired stops initialization. To undo a completed
#' repair, first stop sessions using the environment, then rename
#' `libomp.dylib.orig` to `libomp.dylib`, replacing the link, and delete
#' `libomp.dylib.spacyr-verified`.
#' @seealso [as_entity_patterns()]
#' @examples
#' \dontrun{
#' # academic titles as part of a person's name
#' titles <- c("dr", "dr.", "prof", "prof.", "professor")
#' pats <- as_entity_patterns(list(
#'     label = "PERSON",
#'     pattern = list(list(LOWER = list(IN = titles)),
#'                    list(ENT_TYPE = "PERSON", ENT_IOB = "B"),
#'                    list(ENT_TYPE = "PERSON", ENT_IOB = "I", OP = "*"))))
#' spacy_initialize(entity_patterns = pats)
#' spacy_extract_entity("Prof. Jane Smith met Dr Bob Jones in Paris.")
#' spacy_finalize()
#'
#' # phrases, with labels as names
#' spacy_initialize(entity_patterns = c(ORG = "Acme Widgets", GPE = "Ruritania"))
#' spacy_finalize()
#' }
#' 
#' @export
#' @author Akitaka Matsuo, Johannes B. Gruber
spacy_initialize <- function(model = "en_core_web_sm",
                             entity = TRUE,
                             max_length = NULL,
                             split_hyphens = TRUE,
                             entity_patterns = NULL,
                             overwrite_entities = TRUE,
                             ...) {
  
  if (length(list(...)) > 0) 
    warning("Note that we have deprecated a number of parameters to simplify this function")
  
  if (!is.null(max_length) &&
      (!is.numeric(max_length) || length(max_length) != 1 || !is.finite(max_length) ||
       max_length < 1 || max_length > .Machine$integer.max || max_length != round(max_length)))
    stop("max_length must be a single whole number between 1 and ", .Machine$integer.max)

  if (!is.logical(split_hyphens) || length(split_hyphens) != 1 ||
      is.na(split_hyphens))
    stop("split_hyphens must be TRUE or FALSE")
  if (!is.logical(overwrite_entities) || length(overwrite_entities) != 1 ||
      is.na(overwrite_entities))
    stop("overwrite_entities must be TRUE or FALSE")
  if (!is.null(entity_patterns)) {
    entity_patterns <- as_entity_patterns(entity_patterns)
    if (!nrow(entity_patterns)) entity_patterns <- NULL
  }

  if (!is.null(options("spacy_initialized")$spacy_initialized)) {
    message("spaCy is already initialized")
    return(NULL)
  }
  
  if (!nchar(Sys.getenv("RETICULATE_PYTHON")) > 0) {
    if (!reticulate::virtualenv_exists(Sys.getenv("SPACY_PYTHON", unset = "r-spacyr"))) 
      stop("No spaCy environment found. Use `spacy_install()` to get started.")
    
    if (!py_check_installed("spacy")) 
      stop("spaCy was not found in your environment. Use `spacy_install()` ",
           "to get started.")
    
    reticulate::use_virtualenv(Sys.getenv("SPACY_PYTHON", unset = "r-spacyr"))
  }
  
  # Hugging Face's tokenizers, used by some transformer pipelines, warns
  # repeatedly once the R process forks after it has used its thread pool
  # (#233); a value the user has set, even an empty one (which tokenizers
  # reads as false), is kept. Python copies the environment when it starts,
  # so it is started first, and its own value taken before anything is set,
  # so that both can be restored if initialization fails.
  os <- reticulate::import("os")
  old_parallelism <- Sys.getenv("TOKENIZERS_PARALLELISM", unset = NA_character_)
  old_py_parallelism <- os$environ$get("TOKENIZERS_PARALLELISM")
  parallelism <- if (is.na(old_parallelism)) "false" else old_parallelism
  initialized <- FALSE
  on.exit(if (!initialized) {
    # Python's first, since setting os.environ also sets the process's
    try(if (is.null(old_py_parallelism)) {
      os$environ$pop("TOKENIZERS_PARALLELISM", NULL)
    } else {
      os$environ$`__setitem__`("TOKENIZERS_PARALLELISM", old_py_parallelism)
    }, silent = TRUE)
    if (is.na(old_parallelism)) Sys.unsetenv("TOKENIZERS_PARALLELISM")
    else Sys.setenv(TOKENIZERS_PARALLELISM = old_parallelism)
  }, add = TRUE)
  Sys.setenv(TOKENIZERS_PARALLELISM = parallelism)
  os$environ$`__setitem__`("TOKENIZERS_PARALLELISM", parallelism)

  # before spaCy is imported, which imports torch when it is installed: on
  # macOS, torch's own OpenMP runtime ends the R session when R has loaded
  # another (#325)
  if (is_osx()) {
    # the lock on torch's runtime is held until torch has been loaded, below
    on.exit(openmp_release(), add = TRUE)
    resolve_openmp_conflict()
  }

  spacyr_env$module <- load_spacyr_module()
  spacy_version <- spacyr_env$module$spacy_version()
  check_spacy_version(spacy_version)

  nlp <- tryCatch(
    spacyr_env$module$load_model(
      model, entity,
      if (is.null(max_length)) NULL else as.integer(max_length)),
    error = function(e) {
      if (grepl("E050", conditionMessage(e), fixed = TRUE)) {
        stop("The language model '", model, "' is not installed. ",
             "Install it with `spacy_download_langmodel(\"", model, "\")`, ",
             "or supply the path to a model directory.", call. = FALSE)
      }
      stop(e)
    }
  )
  # before the entity ruler, which tokenizes its phrases with this tokenizer
  if (!split_hyphens) {
    hyph <- spacyr_env$module$keep_hyphens(nlp)
    if (hyph$splits)
      warning("The tokenizer of '", model, "' still splits some hyphenated ",
              "words with split_hyphens = FALSE", call. = FALSE)
    saved <- unlist(hyph$phrase_rulers)
    if (length(saved))
      warning("Phrase patterns of ", paste0("'", saved, "'", collapse = ", "),
              " may not match words with hyphens, since ",
              if (length(saved) == 1) "it was" else "they were",
              " saved with a tokenizer that splits them; ",
              "use split_hyphens = TRUE to match them as saved",
              call. = FALSE)
  }
  if (!is.null(entity_patterns)) {
    ruler <- tryCatch(
      spacyr_env$module$add_entity_ruler(nlp, as.list(entity_patterns),
                                         overwrite_entities),
      error = function(e) {
        msg <- sub("\\s*Run `reticulate::py_last_error\\(\\)`.*$", "",
                   conditionMessage(e))
        stop("spaCy did not accept the entity patterns:\n", msg, call. = FALSE)
      }
    )
    if (!ruler$sets_entities && needs_entities(entity_patterns))
      warning("Some patterns need entities that an earlier component found ",
              "(ENT_TYPE or ENT_IOB), but no component before spacyr's ",
              "entity ruler sets entities, so they will not match",
              if (ruler$ner_disabled) "; use spacy_initialize(entity = TRUE)",
              call. = FALSE)
    retok <- unlist(ruler$retokenizers)
    if (length(retok) && any(vapply(entity_patterns$pattern, is.character, logical(1))))
      warning("Phrase patterns may not match, since ",
              paste0("'", retok, "'", collapse = ", "),
              if (length(retok) == 1) " changes" else " change",
              " the tokens before spacyr's entity ruler; phrases are ",
              "tokenized without ", if (length(retok) == 1) "it" else "them",
              call. = FALSE)
    spacyr_env$entity_ruler <- ruler$name
  }
  spacyr_env$nlp <- nlp
  spacyr_env$entity_patterns <- entity_patterns
  # the rules set entities even without the model's entity recognizer
  options("spacy_entity" = entity || !is.null(entity_patterns))
  initialized <- TRUE
  message("successfully initialized (spaCy Version: ", spacy_version, ", language model: ", model, ")")
  options("spacy_initialized" = TRUE)
  
}

#' Finalize spaCy
#' 
#' Removes the spaCy language model and any parsed documents from the Python
#' session, so that their memory can be released, and allows
#' [spacy_initialize()] to be called again, for instance with a different
#' language model or options.
#'
#' Python itself remains loaded in the R session: once started, it cannot be
#' shut down or switched to a different Python installation or environment
#' without restarting R.
#' @return NULL
#' @export
#' @author Akitaka Matsuo
spacy_finalize <- function() {
  if (is.null(getOption("spacy_initialized"))) {
    stop("Nothing to finalize. spaCy is not initialized")
  }
  # drop the reference to the pipeline, then let Python release its memory
  spacyr_env$nlp <- NULL
  spacyr_env$entity_patterns <- NULL
  spacyr_env$entity_ruler <- NULL
  gc()
  reticulate::import("gc")$collect()
  options("spacy_initialized" = NULL)
}

#' Find spaCy
#' 
#' Locate the user's version of Python for which spaCy installed.
#' @return spacy_python
#' @export
#' @param model name of the language model
#' @param ask logical; if `FALSE`, use the first spaCy installation found; 
#'   if `TRUE`, list available spaCy installations and prompt the user 
#'   for which to use. If another (e.g. `python_executable`) is set, then 
#'   this value will always be treated as `FALSE`.
#'  
#' @keywords internal
#' @importFrom data.table data.table
find_spacy <- function(model = "en_core_web_sm", ask){
  
  .Deprecated(msg = c(
    "spacy now uses the virutal environment 'r-spacyr' by default. ",
    "You can use `reticulate::virtualenv_root()` to find it or set ",
    "the variable RETICULATE_PYTHON to manage your own environment."
  ))
  
}

clear_spacy_options <- function(){
  options(spacy_python_executable = NULL)
  options(spacy_condaenv = NULL)
  options(spacy_virtualenv = NULL)
}


# whether any token pattern requires entities set by an earlier component:
# a token it must match (not optional or negated) that asks for an entity type
# (ENT_TYPE as a non-empty string or IN), or for being inside an entity
# (ENT_IOB "B" or "I"); ENT_TYPE with NOT_IN, for instance, also matches
# tokens outside entities
needs_entities <- function(x) {
  any(vapply(x$pattern, function(p) {
    is.list(p) && any(vapply(p, token_needs_entities, logical(1)))
  }, logical(1)))
}

token_needs_entities <- function(tok) {
  keys <- toupper(names(tok))
  op <- if ("OP" %in% keys) tok[[match("OP", keys)]] else ""
  if (op %in% c("?", "*", "!") || grepl("^\\{0?,", op)) return(FALSE)
  # the values a token attribute asks for: a value itself, or those of IN
  asked <- function(v) {
    if (!is.list(v)) return(as.character(unlist(v)))
    ops <- toupper(names(v))
    if ("IN" %in% ops) as.character(unlist(v[[match("IN", ops)]])) else character()
  }
  ent_type <- unlist(lapply(tok[keys == "ENT_TYPE"], asked))
  ent_iob <- unlist(lapply(tok[keys == "ENT_IOB"], asked))
  any(nzchar(ent_type)) || any(ent_iob %in% c("B", "I", "1", "3"))
}

# spacyr requires spaCy 3 or later
check_spacy_version <- function(version, installing = FALSE) {
  major <- suppressWarnings(as.integer(sub("^v*(\\d+)\\..*$", "\\1", version)))
  if (!is.na(major) && major < 3) {
    if (installing) {
      stop("spacyr requires spaCy 3.0.0 or later; version ", version,
           " cannot be installed.", call. = FALSE)
    }
    stop("spacyr requires spaCy 3.0.0 or later, but version ", version,
         " is installed. Use `spacy_upgrade()` to upgrade it.", call. = FALSE)
  }
  invisible(version)
}
