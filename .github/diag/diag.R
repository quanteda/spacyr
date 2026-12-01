# TEMPORARY diagnostics for the Windows install failure; removed before merge
old_parse <- function(json) {
  req <- regmatches(json, regexpr('"requires_python":\\s*"[^"]*"', json))
  sub('^"requires_python":\\s*"([^"]*)"$', "\\1", req)
}
json <- paste0('{"info":{"description":"spaCy \U0001F4AB \U0001F680 café ',
               '✨ \U0001F30C","requires_python":"<3.15,>=3.9",',
               '"summary":"Industrial-strength NLP"},',
               '"urls":[{"requires_python":">=3.6"}]}')
pypi <- paste(readLines("https://pypi.org/pypi/spacy/3.8.13/json", warn = FALSE), collapse = "")
cat("test JSON, old:", deparse(old_parse(json)), "\n")
cat("test JSON, new:", deparse(spacyr:::parse_requires_python(json)), "\n")
cat("PyPI 3.8.13, old:", deparse(old_parse(pypi)), "\n")
cat("PyPI 3.8.13, new:", deparse(spacyr:::parse_requires_python(pypi)), "\n")
cat("spacy_python_requirement('3.8.13'):", deparse(spacyr:::spacy_python_requirement("3.8.13")), "\n")
cat("spacy_python_requirement('latest'):", deparse(spacyr:::spacy_python_requirement("latest")), "\n")
print(reticulate::virtualenv_starter(spacyr:::spacy_python_requirement("3.8.13"), all = TRUE))
