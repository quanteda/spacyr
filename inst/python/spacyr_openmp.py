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

def lock_open(directory):
    """Open a directory, to lock it with lock_try(). Returns a file descriptor.

    A directory can be opened for reading, and so locked, by every process
    that can load the libraries in it, also one that cannot write there. The
    descriptor is not inherited by processes that this one starts.
    """
    return os.open(directory, os.O_RDONLY)

def lock_try(fd, exclusive):
    """Lock an open directory, shared or exclusive, without waiting.

    Returns whether the lock was obtained: False while another process holds
    a lock that excludes it. A lock that is already held is converted; when
    that fails, whether the lock held before is kept depends on the system,
    so give up a shared lock with lock_unlock() before asking for the
    exclusive one. The lock ends when the descriptor is closed or the process
    ends. Raises OSError if the file system does not support locks.
    """
    import fcntl
    try:
        fcntl.flock(fd, (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH) | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return True

def lock_unlock(fd):
    """Give up the lock on an open directory, keeping it open."""
    import fcntl
    fcntl.flock(fd, fcntl.LOCK_UN)

def lock_close(fd):
    os.close(fd)

def _identity(path):
    """A file as it is now, following links: where it is and which file"""
    st = os.stat(path)
    return "%s dev=%d ino=%d size=%d mtime=%d" % (
        os.path.realpath(path), st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)

def fingerprint(bundled):
    """What a passed test of torch with the runtime at bundled vouches for.

    A list of lines: the Python that ran the test, the link at bundled and
    the runtime it gives, torch's own runtime where it is kept beside it, and
    torch's compiled libraries and version. Any of them changing, as when R
    or torch is updated or the link is changed, gives other lines. None when
    bundled does not lead to a file.
    """
    try:
        lib = os.path.dirname(bundled)
        lines = ["spacyr OpenMP test 1",
                 "python " + " ".join(sys.version.split()),
                 "link " + (os.readlink(bundled) if os.path.islink(bundled) else ""),
                 "runtime " + _identity(bundled)]
        backup = bundled + ".orig"
        kept = os.path.isfile(backup) and not os.path.islink(backup)
        lines.append("original " + (_identity(backup) if kept else ""))
        own = os.path.basename(bundled)
        for directory in (lib, os.path.dirname(lib)):
            for name in sorted(os.listdir(directory)):
                path = os.path.join(directory, name)
                # not the runtime, nor the files that spacyr keeps beside it
                if name.startswith(own) or name.startswith(".spacyr-openmp-"):
                    continue
                if not os.path.isfile(path):
                    continue
                if name.endswith((".dylib", ".so")) or name == "version.py":
                    lines.append("torch " + _identity(path))
        return lines
    except OSError:
        return None

def torch_imported():
    return "torch" in sys.modules
