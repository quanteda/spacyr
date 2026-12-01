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

# Called by spacy_initialize() on macOS after Python has started and before
# spaCy is imported. Returns, invisibly, whether torch's runtime was linked.
resolve_openmp_conflict <- function(python = reticulate::py_config()$python) {
  omp <- load_spacyr_module("spacyr_openmp")
  bundled <- omp$torch_runtime()
  if (is.null(bundled)) return(invisible(FALSE))
  loaded <- as.character(unlist(omp$loaded_runtimes()))
  others <- loaded[!same_file(loaded, bundled)]
  # a link left without its target, as when R has been updated or removed
  dangling <- is_link(bundled) && !file.exists(bundled)

  if (!length(others)) {
    if (dangling) restore_openmp(bundled)
    return(invisible(FALSE))
  }
  # with torch already imported, both runtimes are in use: nothing to gain
  if (omp$torch_imported()) return(invisible(FALSE))

  target <- openmp_link_target(others[1])
  link_openmp(bundled, target)
  if (!imports_torch(python)) {
    # torch may not work with this runtime, or may not work at all
    restore_openmp(bundled)
    if (imports_torch(python))
      stop("PyTorch in this Python environment has its own OpenMP runtime, ",
           "which would end the R session when loaded alongside the one that ",
           "R has loaded (", target, "), and it does not work with R's.\n",
           "Remove torch from the environment if no pipeline needs it, or use ",
           "an environment whose torch works with R's OpenMP runtime.",
           call. = FALSE)
    return(invisible(FALSE))
  }
  message("PyTorch's OpenMP runtime was replaced by a link to the one that R ",
          "uses, since loading both ends the R session ",
          "(see ?spacy_initialize):\n  ", bundled, " -> ", target,
          "\nThe original is kept as ", basename(openmp_backup(bundled)), ".")
  invisible(TRUE)
}

# The path to link to: R's own runtime by the path that does not name R's
# version, so that the link survives an update of R, or else the runtime as
# it was loaded.
openmp_link_target <- function(loaded, r_runtime = file.path(R.home("lib"), "libomp.dylib")) {
  if (file.exists(r_runtime) && same_file(loaded, r_runtime)) r_runtime else loaded
}

openmp_backup <- function(bundled) paste0(bundled, ".orig")

# Replace bundled by a link to target, keeping a regular file as the backup.
# A backup from an earlier version of torch is replaced.
link_openmp <- function(bundled, target) {
  backup <- openmp_backup(bundled)
  moved <- if (is_link(bundled)) file.remove(bundled) else file.rename(bundled, backup)
  linked <- isTRUE(moved) && isTRUE(suppressWarnings(file.symlink(target, bundled)))
  if (!linked) {
    if (isTRUE(moved)) restore_openmp(bundled)
    stop("PyTorch's OpenMP runtime, ", bundled, ", would end the R session when ",
         "loaded alongside the one that R has loaded, and could not be replaced ",
         "by a link to it. Check that you can write to its directory, or run\n  ",
         "ln -sf ", shQuote(target), " ", shQuote(bundled), call. = FALSE)
  }
  invisible(TRUE)
}

# Put torch's own runtime back, if a backup of it exists
restore_openmp <- function(bundled) {
  backup <- openmp_backup(bundled)
  if (!file.exists(backup)) return(invisible(FALSE))
  if (is_link(bundled)) file.remove(bundled)
  invisible(file.rename(backup, bundled))
}

# whether torch can be imported, in a process of its own; the working
# directory is not searched
imports_torch <- function(python) {
  code <- "import sys; sys.path[:] = [p for p in sys.path if p]; import torch"
  status <- suppressWarnings(system2(python, c("-c", shQuote(code)),
                                     stdout = FALSE, stderr = FALSE))
  identical(as.integer(status), 0L)
}

is_link <- function(path) {
  link <- Sys.readlink(path)
  !is.na(link) & nzchar(link)
}

# whether each of x is the same file as y, following links
same_file <- function(x, y) {
  normalizePath(x, mustWork = FALSE) == normalizePath(y, mustWork = FALSE)
}
