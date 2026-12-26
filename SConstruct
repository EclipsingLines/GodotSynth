#!/usr/bin/env python
import os
import sys

from methods import print_error


libname = "godot_synth"
projectdir = "project/addons"

localEnv = Environment(tools=["default"], PLATFORM="")

customs = ["custom.py"]
customs = [os.path.abspath(path) for path in customs]

opts = Variables(customs, ARGUMENTS)
# For tools/rt_check.sh, which builds into a copy of the tree: never for a release.
opts.Add(BoolVariable("rt_check", "Mark the audio thread's mix for tools/rt_check.sh (Linux test builds only)", False))
opts.Update(localEnv)
ARGUMENTS.pop("rt_check", None)  # Or godot-cpp's script warns about it

Help(opts.GenerateHelpText(localEnv))

env = localEnv.Clone()

submodule_initialized = False
dir_name = 'godot-cpp'
if os.path.isdir(dir_name):
    if os.listdir(dir_name):
        submodule_initialized = True

if not submodule_initialized:
    print_error("""godot-cpp is not available within this folder, as Git submodules haven't been initialized.
Run the following command to download godot-cpp:

    git submodule update --init --recursive""")
    sys.exit(1)

env = SConscript("godot-cpp/SConstruct", {"env": env, "customs": customs, "api_version": "4.7"})

# Add debug symbols and optimization settings
if env["target"] == "template_debug":     # Debug symbols in binary
    env.Append(CPPDEFINES=["DEBUG_ENABLED"])

if localEnv["rt_check"]:
    if env["platform"] != "linux":
        print_error("rt_check=yes is for Linux only.")
        Exit(1)
    # A clone, so that godot-cpp is built as without the option: below the lines
    # that change the environment it shares. With line numbers
    # and frame pointers for the report, and not stripped.
    env = env.Clone()
    env.Append(CPPDEFINES=["SYNTH_RT_CHECK"])
    env.Append(CCFLAGS=["-g1", "-fno-omit-frame-pointer"])
    env.Append(LIBS=["dl"])
    env["LINKFLAGS"] = [flag for flag in env["LINKFLAGS"] if flag != "-s"]

# Collect every .cpp under src/synth/, at any depth. SCons' Glob() treats "**"
# like "*" (one directory level, not recursive), so walk the tree instead.
# A source list that silently matched nothing is what produced the 3-16 KB
# "stub" libraries of early 2025 (issue #20), so an empty list is fatal.
source_root = "src/synth"
sources = []
for dirpath, dirnames, filenames in os.walk(source_root):
    dirnames.sort()
    for filename in sorted(filenames):
        if filename.endswith(".cpp"):
            sources.append(File(os.path.join(dirpath, filename)))

if not sources:
    print_error("No .cpp sources found under '{}'. Refusing to build an empty library.".format(source_root))
    Exit(1)
print("godot_synth: compiling {} source files from {}/ (target={})".format(len(sources), source_root, env["target"]))

if env["target"] in ["editor", "template_debug"]:
    try:
        doc_data = env.GodotCPPDocData("src/gen/doc_data.gen.cpp", source=Glob("doc_classes/*.xml"))
        sources.append(doc_data)
    except AttributeError:
        print("Not including class reference as we're targeting a pre-4.3 baseline.")

file = "{}{}{}".format(libname, env["suffix"], env["SHLIBSUFFIX"])
filepath = ""

# Set up file paths to match gdextension file
if env["platform"] == "windows":
    # Replace "template_debug" with just "debug" in the filename
    target_type = "debug" if env["target"] == "template_debug" else "release"
    file = "lib{}.{}.{}.{}{}".format(
        libname,
        env["platform"],
        target_type,  # Using our simplified target_type variable
        env["arch"],
        env["SHLIBSUFFIX"]
    )
elif env["platform"] == "macos" or env["platform"] == "ios":
    filepath = "{}.framework/".format(env["platform"])
    target_type = "debug" if env["target"] == "template_debug" else "release"
    file = "lib{}.{}.{}".format(
        libname,
        env["platform"],
        target_type  # Using our simplified target_type variable
    )
else:  # Linux, Android, etc.
    target_type = "debug" if env["target"] == "template_debug" else "release"
    arch_name = env["arch"]
    # A web export with Thread Support needs its own library. The one without
    # threads keeps the name it has always had.
    if env["platform"] == "web" and env["threads"]:
        arch_name += ".threads"
    file = "lib{}.{}.{}.{}{}".format(
        libname,
        env["platform"],
        target_type,  # Using our simplified target_type variable
        arch_name,
        env["SHLIBSUFFIX"]
    )

libraryfile = "godot_synth/bin/{}.{}{}".format(env["platform"], filepath, file)
library = env.SharedLibrary(
    libraryfile,
    source=sources,
)

copy = env.InstallAs("{}/godot_synth/bin/{}{}".format(projectdir, filepath, file), library)

default_args = [library, copy]
Default(*default_args)
