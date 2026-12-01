# Finds the OpenMP runtimes that matter to spacyr on macOS: those already
# loaded in the process, and the one that PyTorch bundles. Loaded by
# spacy_initialize() before spaCy is imported, so it must import nothing but
# the standard library: importing spaCy imports torch when it is installed,
# and torch's own copy of the runtime aborts the process when R has already
# loaded another (issue 325).

import ctypes
import importlib.util
import os
import sys

RUNTIME = "libomp.dylib"

def loaded_runtimes():
    """Paths of the OpenMP runtimes loaded in this process, as loaded."""
    if sys.platform != "darwin":
        return []
    dyld = ctypes.CDLL(None)
    dyld._dyld_image_count.restype = ctypes.c_uint32
    dyld._dyld_get_image_name.argtypes = [ctypes.c_uint32]
    dyld._dyld_get_image_name.restype = ctypes.c_char_p
    paths = []
    for i in range(dyld._dyld_image_count()):
        name = dyld._dyld_get_image_name(i)
        if name and os.path.basename(name) == RUNTIME.encode():
            paths.append(os.fsdecode(name))
    return paths

def torch_runtime():
    """Path of the OpenMP runtime in torch's package directory, or None.

    The path is returned also when it is a link whose target is missing.
    torch is located without being imported.
    """
    try:
        spec = importlib.util.find_spec("torch")
    except (ImportError, ValueError):
        return None
    if spec is None:
        return None
    for location in spec.submodule_search_locations or []:
        path = os.path.join(location, "lib", RUNTIME)
        if os.path.lexists(path):
            return path
    return None

def same_file(a, b):
    """Whether two paths are the same file, following links.

    Files are compared by their identity in the file system, not by their
    paths, so two hard links to a file are the same file. False when either
    path does not exist, as for a link whose target is missing.
    """
    try:
        return os.path.samefile(a, b)
    except OSError:
        return False

def torch_imported():
    return "torch" in sys.modules
