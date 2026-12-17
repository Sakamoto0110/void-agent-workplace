"""Isolated, offline Pixie qualification. Invoke through Invoke-PixieQualification.ps1."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess as sp
import sys
import time
import uuid
import zipfile
from xml.sax.saxutils import quoteattr


def require(ok, reason):
    if not ok:
        raise RuntimeError(str(reason))


def require_container():
    # TokenIsAppContainer distinguishes restricted child execution from host invocation.
    from ctypes import wintypes as w
    a = ctypes.WinDLL("advapi32", use_last_error=True)
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    token, result, size = w.HANDLE(), w.DWORD(), w.DWORD()
    require(a.OpenProcessToken(w.HANDLE(-1), 8, ctypes.byref(token)), "No process identity")
    try:
        require(a.GetTokenInformation(token, 29, ctypes.byref(result), 4, ctypes.byref(size))
                and result.value == 1, "Require a contained laboratory process")
    finally:
        k.CloseHandle(token)


def plain(path):
    path = Path(path)
    require(path.is_absolute() and '..' not in path.parts and path.is_relative_to(lab), path)
    current = path
    while current.is_relative_to(lab):
        require(not (current.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT), current)
        current = current.parent
    return path


def load(path):
    return json.loads(plain(path).read_bytes())


def mkdir(path):
    if not path.exists():
        mkdir(path.parent)
        path.mkdir(exist_ok=True)
    return plain(path)


def receipt(path, data):
    mkdir(path.parent)
    if path.exists():
        require(load(path) == data, f"Immutable record differs at {path}")
    else:
        with path.open("x", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
    return data


def digest(file, name="sha256"):
    with plain(file).open("rb") as f:
        return hashlib.file_digest(f, name).hexdigest()


def raw_hash(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def run(argv, cwd=None, timeout=900, env=None, expected=0):
    cwd = plain(cwd or work)
    args = list(map(str, argv))
    logfile = logs / f"{time.time_ns()}-{uuid.uuid4().hex[:8]}-{Path(args[0]).stem}.log"
    if Path(args[0]).name != "cl.exe":
        print(logfile.name, args[1:4], flush=True)
    start = time.monotonic()
    with logfile.open("xb") as f:
        result = sp.run(args, cwd=cwd, env=env, stdout=f, stderr=sp.STDOUT, stdin=sp.DEVNULL,
                        timeout=timeout, creationflags=sp.CREATE_NO_WINDOW)
    receipt(logfile.with_suffix(".json"), dict(command=args, cwd=str(cwd), exitCode=result.returncode,
            stage=stage, temp=env.get("TEMP") if env else None, expectedExitCode=expected,
            elapsed=time.monotonic() - start, sha256=digest(logfile)))
    out = logfile.read_text(encoding="utf-8-sig", errors="replace").strip()
    if result.returncode != expected:
        raise RuntimeError(f"{logfile} exited {result.returncode}\n{out[-4000:]}")
    return out


def git(repo, *args):
    return run([gitexe, "-c", "safe.directory=" + repo.as_posix(), "-c", "core.autocrlf=false",
                "-c", "core.longpaths=true", "-c", "core.fsmonitor=false",
                "-c", "user.name=VAW Lab", "-c", "user.email=pixie-deployment@lab.invalid",
                "--no-optional-locks", *args], repo, timeout=120)


def inspect_repo(name):
    root = plain(workspace / name)
    metadata = plain(root / ".git")
    require(metadata.is_dir() and not (metadata / "objects/info/alternates").exists(), "Linked Git objects")
    for args in ([], ["--push"]):
        resolved = git(root, "remote", "get-url", "--all", *args, "origin")
        require(Path(resolved) == lab / "GitRemotes" / (name + ".git"), "Unexpected Git destination")
    require(git(root, "diff-index", "--cached", "--name-only", "HEAD") == "", "Pending Git index")
    require(git(root, "diff", "--name-only") == "", "Dirty source tree")
    return root


def contract_source(name):
    # These types are built inside the real lab products and invoked through
    # the Editor assembly. Generation A has no equivalent method or type.
    source = {
        "PixieLib": ("dotnet/PixieLib", "LibContract", '"Lib/2"'),
        "PixieInspector": ("PixieInspector", "InspectorContract", '"Inspector/2:" + LibContract.Read()'),
        "PixieEditor": ("src", "EditorContract", '"Editor/2:" + InspectorContract.Read()')
    }
    if name not in source:
        return None, None
    directory, typename, expression = source[name]
    text = ("// Test-only, unpublishable deployment fixture.\nnamespace DeploymentFixture;\n"
            f"public static class {typename}\n{{\n"
            "    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]\n"
            f"    public static string Read() => {expression};\n}}\n")
    return directory + "/DeploymentFixture.cs", text



def coordinate():
    # The approved public SDK uses older fixed Inspector inputs. Make the candidate
    # dependency update visible as actual commits with traceable source hashes.
    mapping = {
        "PixieInspector": ("PixieInspector/PixieInspector.csproj",
            [('Include="PixieLib" Version="0.2.0"', 'Include="PixieLib" Version="[0.2.1]"', 1)]),
        "PixieEditor": ("src/PixieEditor.csproj", [
            ("0.3.0-pixie021.3", "0.4.0", 4),
            ('Include="PixieInspector.ImGui" Version="0.3.0"', 'Include="PixieInspector.ImGui" Version="[0.4.0]"', 1)])
    }
    refs = {}
    for name in products:
        repo = inspect_repo(name)
        branch = git(repo, "branch", "--show-current")
        base = git(repo, "rev-parse", "refs/heads/main")
        head = git(repo, "rev-parse", "HEAD")
        require(branch in ("main", "candidate/qualified"), "Unexpected candidate branch")
        expected = {"PixieLib": "0.2.1.0", "PixieInspector": "0.4.0.0", "PixieEditor": "0.4.0.0", "PixieEngine": "0.6.0.0"}
        require(load(repo / "version.json")["version"] == expected[name], "Review changed product versions")
        source = {"base": base}
        fixture, text = contract_source(name)
        current_fixture = fixture and (repo / fixture).exists()
        pinned = git(repo, "rev-parse", "HEAD^") if current_fixture else head
        if name in mapping:
            rel, edits = mapping[name]
            path = plain(repo / rel)
            previous = git(repo, "rev-parse", f"{base}:{rel}")
            if branch == "main":
                require(head == base and path.stat().st_nlink == 1, path)
                initial = path.read_bytes()
                updated = initial
                for token, replacement, count in edits:
                    require(updated.count(token.encode()) == count, f"Source drift for {rel} and {token}")
                    updated = updated.replace(token.encode(), replacement.encode())
                receipt(work / f"{name}-intent.json", {"base": base, "path": rel,
                    "old": hashlib.sha256(initial).hexdigest(), "new": hashlib.sha256(updated).hexdigest()})
                git(repo, "switch", "-c", "candidate/qualified")
                path.write_bytes(updated)
                git(repo, "add", "--", rel)
                git(repo, "commit", "-m", "Pin coordinated laboratory package inputs", "--", rel)
                head = git(repo, "rev-parse", "HEAD")
                branch = "candidate/qualified"
                pinned = head
            require(git(repo, "rev-parse", pinned + "^") == base and
                    git(repo, "diff", "--name-only", base, pinned) == rel, "Unexpected candidate delta")
            requested = git(repo, "show", f"{base}:{rel}")
            for old, new, n in edits:
                require(requested.count(old) == n, f"Unexpected base pin count for {rel}")
                requested = requested.replace(old, new)
            require(path.read_text(encoding="utf-8-sig").strip() == requested, "Dependency pins absent")
            source.update(path=rel, oldBlob=previous, newBlob=git(repo, "rev-parse", f"{head}:{rel}"),
                          sha256=digest(path))
        else:
            require(pinned == base, "Unexpected uncoordinated source")
        if fixture:
            path = repo / fixture
            if not current_fixture:
                receipt(work / f"{name}-contract-intent.json", {"parent": head, "path": fixture,
                        "sha256": hashlib.sha256(text.encode()).hexdigest()})
                if branch == "main":
                    git(repo, "switch", "-c", "candidate/qualified")
                plain(path.parent)
                with path.open("x", encoding="utf8", newline="\n") as stream:
                    stream.write(text)
                git(repo, "add", "--", fixture)
                git(repo, "commit", "-m", "Add laboratory-only mixed generation contract", "--", fixture)
                head = git(repo, "rev-parse", "HEAD")
            require(git(repo, "diff", "--name-only", pinned, head) == fixture
                    and plain(path).read_bytes() == text.encode() and git(repo, "branch", "--show-current")
                    == "candidate/qualified", "Unexpected generation B contract")
            source.update(fixture=fixture, fixtureSha256=digest(path))
        source.update(commit=head, tree=git(repo, "rev-parse", "HEAD^{tree}"))
        refs[name] = source
    receipt(work / "source.json", refs)


def selected_repo(name, node):
    repo = inspect_repo(name)
    if "integratedRef" in node:
        repo = plain(lab / "GitRemotes" / (name + ".git"))
        require(git(repo, "rev-parse", "--is-bare-repository") == "true" and
                git(repo, "rev-parse", "--verify", node["integratedRef"]) == node["commit"],
                "Integrated ref changed")
    else:
        require(git(repo, "rev-parse", "HEAD") == node["commit"], "Candidate drift")
    require(git(repo, "rev-parse", node["commit"] + "^{tree}") == node["tree"], "Source drift")
    return repo


def prepare_source(name):
    node = load(work / "source.json")[name]
    repo = selected_repo(name, node)
    dest = work / "src" / name
    if not dest.exists():
        archive = work / f"{name}-{uuid.uuid4().hex}.zip"
        git(repo, "archive", "--format=zip", "--output", archive, node["commit"])
        stage = mkdir(work / ("export-" + uuid.uuid4().hex))
        with zipfile.ZipFile(archive) as z:
            for info in z.infolist():
                key = Path(info.filename)
                require(not key.is_absolute() and not key.drive and ".." not in key.parts and
                        ":" not in info.filename and not stat.S_ISLNK(info.external_attr >> 16), key)
                z.extract(info, stage)
        archive.unlink()
        mkdir(dest.parent)
        stage.rename(dest)
    return plain(dest)


def verify_stable():
    snapshot = load(stable / "snapshot.json")
    require(snapshot["snapshotId"] == "42c0244c46600ac1651c9d42b992014b2025bc88bc7fe6438314355d37ba3dc3",
            "Wrong generation 4 snapshot")
    pins = {}
    for item in snapshot["artifacts"]:
        root = stable / item["id"]
        entries = {f["path"]: f for f in item["files"]}
        require(len(entries) == len(item["files"]), "Duplicate input")
        for key, pin in entries.items():
            file = root / key
            require(file.is_relative_to(root) and digest(file) == pin["sha256"]
                    and file.stat().st_size == pin["length"], f"Changed generation 4 file {key}")
            if item["id"] in ("pixie-inspector", "pixie-lib"):
                require(digest(stable / "pixie-editor" / key) == pin["sha256"], "Mismatched editor package")
        pins[item["id"]] = len(entries)
    require(len(pins) == 5 and sum(pins.values()) == 819, "Incomplete inputs")
    receipt(work / "stable-pins.json", {"snapshotId": snapshot["snapshotId"], "verified": pins})


def sdk_selection(sdk):
    catalog = load(sdk / "sdk.json")
    release, = (x for x in catalog["profiles"] if x["profile"] == "authoring" and x["configuration"] == "Release")
    profile = sdk / release["manifest"]
    require(digest(profile) == release["manifestSha256"], "SDK profile changed")
    return {"sdkId": catalog["sdkId"], "sdkBuildId": release["sdkBuildId"],
            "manifestSha256": digest(sdk / "sdk.json"), "abi": load(profile)["cApiVersion"]}


def inspect_consumer(sdk, exe, evidence):
    runtime = exe.parent / "pixie.dll"
    expected = sdk_selection(sdk)
    identity = json.loads(run([exe], exe.parent))
    require(identity["headerSdkId"] == identity["sdk"]["sdkId"] == expected["sdkId"]
            and identity["headerBuildId"] == identity["sdk"]["sdkBuildId"] == expected["sdkBuildId"]
            and identity["entityLifecycle"] == "passed" and identity["apiVersion"] == expected["abi"]
            and Path(identity["runtimePath"]) == runtime
            and digest(runtime) == digest(sdk / "profiles/authoring/Release/bin/pixie.dll"),
            "SDK consumer loaded incompatible inputs")
    receipt(evidence, {"identity": identity, "consumer": digest(exe), "runtime": digest(runtime)})


def package_revision(file):
    import xml.etree.ElementTree as ET
    with zipfile.ZipFile(plain(file)) as z:
        meta, = [key for key in z.namelist() if key.endswith(".nuspec")]
        repo, = ET.fromstring(z.read(meta)).findall(".//{*}repository")
        commit = repo.attrib["commit"]
    require(re.fullmatch("[a-f0-9]{40}", commit), "Unpinned package source")
    return commit


def stable_sources():
    artifacts = {x["id"]: x for x in load(stable / "snapshot.json")["artifacts"]}
    selected = {}
    for name, key in zip(products, ("pixie-lib", "pixie-inspector", "pixie-sdk", "pixie-editor"), strict=True):
        commit = artifacts[key]["source"]["commit"]
        files = []
        if name in ("PixieLib", "PixieInspector"):
            files = sorted((stable / "pixie-managed-feed").rglob(name.lower() + ".*.nupkg"))
            package_commit, = {package_revision(p) for p in files}
            require(commit in (None, package_commit), "Contradictory source identity")
            commit = package_commit
            for f in files:
                filename = "PixieInspector.ImGui.dll" if ".imgui." in f.name.lower() else name + ".dll"
                pinned_assembly(f, filename, stable / "pixie-editor" / filename)
        require(re.fullmatch("[a-f0-9]{40}", commit), "Missing stable source identity")
        tree = git(workspace / name, "rev-parse", "--verify", commit + "^{tree}")
        require(re.fullmatch("[a-f0-9]{40}", tree), "Missing stable source tree")
        selected[name] = dict(commit=commit, tree=tree, location=key,
                              packages=[p.relative_to(lab).as_posix() for p in files])
    receipt(work / "stable-source.json", selected)



def stable_test():
    verify_stable()
    stable_sources()
    sdk = stable / "pixie-sdk"
    folder = mkdir(work / "consumer-v4")
    # This consumer was built using exactly the original MSVC tuple, confirmed by
    # both header identities and the dynamic loader. Do not spoof compiler metadata.
    exe = folder / "baseline-sdk-consumer.exe"
    for f in [stable / "consumer-v4" / exe.name, *(sdk / "profiles/authoring/Release/bin").glob("*.dll")]:
        dst = folder / f.name
        if not dst.exists():
            shutil.copyfile(plain(f), dst)
        require(digest(dst) == digest(f), dst)
    inspect_consumer(sdk, exe, work / "stable-consumer.json")
    editor_probe(stable / "pixie-editor", sdk, work / "stable-editor.json")


def setup_native():
    kits = Path(os.environ["ProgramFiles(x86)"]) / "Windows Kits/10"
    vs = Path(os.environ["ProgramFiles"]) / "Microsoft Visual Studio/18/Community"
    cmake = vs / "Common7/IDE/CommonExtensions/Microsoft/CMake"
    toolset = vs / "VC/Tools/MSVC/14.52.37025"
    version = "10.0.26100.0"
    sdk = kits / "Include" / version
    include = [toolset / "include", *(sdk / k for k in ("ucrt", "shared", "um", "winrt", "cppwinrt"))]
    libs = [toolset / "lib/x64", *(kits / "Lib" / version / k for k in ("ucrt/x64", "um/x64"))]
    bins = [toolset / "bin/Hostx64/x64", kits / "bin" / version / "x64",
            cmake / "CMake/bin", cmake / "Ninja"]
    for path in include + libs + bins:
        require(path.is_dir(), path)
    os.environ.update({
        "PATH": os.pathsep.join(map(str, bins)) + os.pathsep + os.environ["PATH"],
        "LIB": os.pathsep.join(map(str, libs)), "INCLUDE": os.pathsep.join(map(str, include)),
        "WindowsSDKVersion": version + "\\", "WindowsSdkDir": str(kits) + "\\",
        "VCToolsInstallDir": str(toolset) + "\\", "VSINSTALLDIR": str(vs) + "\\",
        "VCToolsRedistDir": str(vs / "VC/Redist/MSVC" / toolset.name) + "\\",
        "VSCMD_ARG_TGT_ARCH": "x64", "VSCMD_ARG_HOST_ARCH": "x64",
        "CMAKE_BUILD_PARALLEL_LEVEL": str(jobs), "CC": "cl", "CXX": "cl",
    })
    tool_versions = {}
    for name in ("cmake", "ctest", "ninja", "cl", "link", "rc", "mt", "nmake"):
        file = Path(shutil.which(name + ".exe") or "")
        require(file.parent in bins, (name, file))
        tool_versions[name] = {"path": str(file), "sha256": raw_hash(file)}
    receipt(work / "native-tools-nmake.json", tool_versions)


def warm_objects(b, tests=False):
    # NMake runs one source at a time. Execute the compiler database emitted
    # by this exact CMake configuration with bounded concurrency. NMake then
    # owns dependency checks, all remaining targets, linking, and installation.
    from concurrent.futures import ThreadPoolExecutor
    api = ctypes.WinDLL("shell32").CommandLineToArgvW
    api.argtypes = (ctypes.c_wchar_p, ctypes.POINTER(ctypes.c_int))
    api.restype = ctypes.POINTER(ctypes.c_wchar_p)
    free = ctypes.WinDLL("kernel32").LocalFree
    free.argtypes = (ctypes.c_void_p,)
    free.restype = ctypes.c_void_p
    commands = []
    objects = set()
    for row in load(b / "compile_commands.json"):
        key = row["output"]
        if tests and not key.startswith(("tests/CMakeFiles/runtime-tests.dir/",
                                         "tests/CMakeFiles/independent-destinations-tests.dir/",
                                         "tests/CMakeFiles/lighting-tests.dir/")):
            continue
        if not tests and key.startswith(("samples/", "capi/", "tests/", "pixie-export/")):
            continue
        dst = b / key
        require(dst.is_relative_to(b) and dst.suffix == ".obj" and dst not in objects, dst)
        objects.add(dst)
        if dst.is_file():
            continue
        count = ctypes.c_int()
        vector = api(row["command"], ctypes.byref(count))
        require(vector, "Command-line decoding failed")
        try:
            args = vector[:count.value]
        finally:
            free(vector)
        cwd = plain(row["directory"])
        require(cwd.is_relative_to(b) and Path(args[0]) == Path(shutil.which("cl.exe")) and
                "-c" in args and "-Z7" in args and plain(row["file"]).is_relative_to(work) and
                any(a.startswith("/Fo") and cwd / a[3:] == dst for a in args), row["file"])
        mkdir(dst.parent)
        commands.append((args, cwd))
    if not commands:
        return
    print("MSVC compilation units:", len(commands), flush=True)
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        list(pool.map(lambda cmd: run(*cmd), commands))



def engine(preconfigure=False):
    repo = prepare_source("PixieEngine")
    setup_native()
    units = []
    for profile, configs in (("authoring", ["Release", "Debug"]), ("shipping", ["Release"])):
        dev = profile == "authoring"
        for config in configs:
            if preconfigure and profile == "authoring" and config == "Release":
                continue
            b = work / ("n-" + profile[0] + config[0])
            run(["cmake", "-S", repo, "-B", b, "-G", "NMake Makefiles",
                 "-DCMAKE_CONFIGURATION_TYPES=" + config, "-DCMAKE_BUILD_TYPE=" + config,
                 "-DCMAKE_MSVC_DEBUG_INFORMATION_FORMAT=Embedded",
                 "-DMSVC_REDIST_DIR=" + Path(os.environ["VCToolsRedistDir"]).as_posix(),
                 "-DCMAKE_EXPORT_COMPILE_COMMANDS=ON",
                 "-DPIXIE_SDK_PROFILE=" + profile, "-DPIXIE_OUTPUT_ROOT=" + (work / ("bin-" + profile[0])).as_posix(),
                 "-DPIXIE_DEVELOPMENT=" + ("ON" if dev else "OFF"),
                 "-DPIXIE_DEV_CHANNEL=OFF", "-DPIXIE_BUILD_SAMPLES=" + ("ON" if dev else "OFF"),
                 "-DPIXIE_ENGINE_BUILD_TESTS=" + ("ON" if dev else "OFF"),
                 "-DPIXIE_BUILD_TOOLS=OFF", "-DPIXIE_SDK_INSTALL=ON", "-DPython3_EXECUTABLE=" + python.as_posix()])
            if preconfigure:
                continue
            unit = work / ("u-" + profile[0] + config[0])
            warm_objects(b)
            run(["cmake", "--build", b, "--config", config, "--parallel", jobs, "--target",
                 "pixie-player", "pixie_shared", "pixie_math", "glfw"], timeout=2400)
            run(["cmake", "--install", b, "--config", config, "--prefix", unit, "--component", "PixieSDK"])
            units += ["--unit", unit]
    if preconfigure:
        return
    finish_engine(repo, units)


def finish_engine(repo, units):
    if not (candidate_sdk / "sdk.json").exists():
        run([python, "-B", repo / "scripts/sdk/assemble_sdk.py", "compose", *units, "--output", candidate_sdk])
    details = json.loads(run([python, "-B", repo / "scripts/sdk/verify_sdk.py", candidate_sdk,
                             "--complete", "--query-runtime"]))
    require(details["profileCount"] == 3 and details["manifestSha256"] == digest(candidate_sdk / "sdk.json"),
            "Incomplete SDK")
    receipt(work / "sdk-verified.json", details)
    checks = []
    for config in ("Release", "Debug"):
        output = work / ("engine-" + config + "-" + uuid.uuid4().hex[:10] + ".xml")
        engine_tests(config, output)
        checks.append(fingerprint(output))
    out = work / "PixieEngine.zip"
    if not out.exists():
        archive(candidate_sdk, out)
    receipt(work / "engine.json", {"source": load(work / "source.json")["PixieEngine"],
        "sdk": sdk_selection(candidate_sdk), "artifact": fingerprint(out),
        "checks": checks})


def scratch_path():
    # MSVC weakly_canonical checks each ancestor when a payload does not exist.
    # Only this approved lab alias is traversable all the way from its root.
    root = plain(lab / "PixieTemporary")
    part = attempt + "-" + uuid.uuid4().hex[:10]
    destination = mkdir(root / part)
    alias = Path("V:/PixieTemporary") / part
    require(alias.samefile(destination), "Unexpected scratch alias")
    return str(alias)


def engine_tests(config, output):
    b = work / ("n-a" + config[0])
    warm_objects(b, tests=True)
    run(["cmake", "--build", b, "--config", config, "--target",
         "runtime-tests", "independent-destinations-tests", "lighting-tests"], timeout=1400)
    scratch = scratch_path()
    run(["ctest", "--test-dir", b, "-C", config, "--output-on-failure", "--no-tests=error",
         "--output-junit", output, "-R", "^(runtime-tests|independent-destinations|lighting-tests)$"],
        env=dict(os.environ, TEMP=scratch, TMP=scratch))


def consumer(unit=False):
    setup_native()
    sdk = work / "u-aR" if unit else candidate_sdk
    b = work / ("consumer-unit" if unit else "consumer")
    evidence = work / ("unit-consumer.json" if unit else "candidate-consumer.json")
    if evidence.exists():
        inspect_consumer(sdk, b / "baseline-sdk-consumer.exe", evidence)
        return
    if b.exists():
        # A failed post-build copy can leave an executable newer than its
        # inputs. Retain it as evidence and rebuild from a fresh directory.
        plain(b).rename(work / ("failed-consumer-" + uuid.uuid4().hex))
    scratch = scratch_path()
    alias = Path(scratch)
    target = alias / "package"
    env = dict(os.environ, TEMP=scratch, TMP=scratch)
    run(["cmake", "-S", stable / "sdk-consumer", "-B", alias / "build", "-G", "NMake Makefiles",
         "-DCMAKE_BUILD_TYPE=Release", "-DPIXIE_ENGINE_MODE=PACKAGE", "-DPIXIE_SDK_PROFILE=authoring",
         "-DCMAKE_RUNTIME_OUTPUT_DIRECTORY=" + target.as_posix(),
         "-DCMAKE_POLICY_DEFAULT_CMP0141=NEW", "-DCMAKE_MSVC_DEBUG_INFORMATION_FORMAT=Embedded",
         "-DPIXIE_SDK_ROOT=" + sdk.as_posix()], env=env)
    # Exercise the package's own copy script independently and then again
    # through the unmodified generated target. Retain both command receipts.
    run(["cmake", "-P", alias / "build/pixie-stage-baseline-sdk-consumer-Release.cmake"], env=env)
    provider = sdk / "profiles/authoring/Release/bin"
    expected = {f.name: digest(f) for f in provider.glob("*.dll")}
    require(expected and {f.name: digest(f) for f in plain(target.resolve()).glob("*.dll")} == expected,
            "Independent SDK staging differs")
    run(["cmake", "--build", alias / "build"], env=env)
    installed = plain(target.resolve())
    require(installed.is_relative_to(lab / "PixieTemporary"), "Unexpected staging directory")
    shutil.copytree(installed, b)
    require({f.name: digest(f) for f in b.glob("*.dll")} == expected, "Missing native dependencies")
    inspect_consumer(sdk, b / "baseline-sdk-consumer.exe", evidence)


def archive(root, out):
    tmp = out.with_name(str(uuid.uuid4()) + ".zip")
    with zipfile.ZipFile(tmp, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=3) as z:
        for f in sorted(root.rglob("*")):
            if f.is_file():
                z.writestr(zipfile.ZipInfo(f.relative_to(root).as_posix(), date_time=(2000, 1, 1, 0, 0, 0)),
                           plain(f).read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=3)
    tmp.rename(out)


def fingerprint(file):
    return {"path": file.relative_to(work).as_posix(), "sha256": digest(file), "size": file.stat().st_size}


def feed_config():
    entries = load(inputs / "third-party.json")["files"]
    feed = plain(inputs / "ThirdParty")
    require({f.name for f in feed.iterdir()} == {i["name"] for i in entries}, "Third-party set changed")
    for row in entries:
        require(not row["name"].lower().startswith("pixie") and digest(feed / row["name"]) == row["sha256"],
                row["name"])
    config = work / "NuGet.Config"
    text = ('<configuration><packageSources><clear/><add key="offline" value=' + quoteattr(str(feed)) +
            '/><add key="coordinated" value=' + quoteattr(str(products_feed)) +
            '/></packageSources><fallbackPackageFolders><clear/></fallbackPackageFolders></configuration>')
    if not config.exists():
        config.write_text(text, encoding="utf8")
    require(plain(config).read_text(encoding="utf8") == text, "NuGet inputs changed")
    return config


def build(project, config, *flags, publish=None):
    # Every attempt has its own NuGet cache, without access to production
    # package sources. The verifier rechecks the bytes and each source.
    common = ["-p:Configuration=Release", "-p:NuGetAudit=false", "-p:UseSharedCompilation=false",
              "-p:RestorePackagesWithLockFile=true", "-p:PixieUseLocalConfiguration=false",
              "-p:EnableWindowsTargeting=true", "-p:RestoreFallbackFolders=", *flags]
    run([dotnet, "restore", project, "--configfile", config, "-m:1", "--disable-parallel", *common], project.parent)
    run([dotnet, "restore", project, "--configfile", config, "-m:1", "--disable-parallel", "--locked-mode", *common], project.parent)
    args = ["build", project] if not publish else ["publish", project, "-o", publish]
    run([dotnet, *args, "--no-restore", "-m:1", *common], project.parent)


def editor_probe(editor, sdk, evidence):
    folder = mkdir(work / "probe")
    project = folder / "Probe.csproj"
    code = plain(recipe / "Probe.cs")
    spec = ('<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net10.0</TargetFramework>'
            '<OutputType>Exe</OutputType><Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings>'
            '</PropertyGroup><ItemGroup><Compile Include=' + quoteattr(str(code)) + '/></ItemGroup></Project>')
    if not project.exists():
        project.write_text(spec, encoding="utf8")
    require(plain(project).read_text(encoding="utf8") == spec, project)
    build(project, feed_config())
    expected = sdk_selection(sdk)
    report = json.loads(run([dotnet, folder / "bin/Release/net10.0/Probe.dll", editor, sdk,
                            expected["sdkId"], expected["sdkBuildId"], expected["manifestSha256"],
                            "A" if sdk == stable / "pixie-sdk" else "B"]))
    require(all(report[k] == expected[k] for k in ("sdkId", "sdkBuildId", "manifestSha256")), "Wrong SDK")
    require(report["engineSha256"] == digest(sdk / "profiles/authoring/Release/bin/pixie.dll"), "Runtime mismatch")
    for name, value in report["assemblies"].items():
        require(value == digest(editor / f"{name}.dll"), "Wrong assembly")
    receipt(evidence, report)


def pack(repo, project, *options):
    product = project.relative_to(work / "src").parts[0]
    commit = load(work / "source.json")[product]["commit"]
    run([dotnet, "pack", project, "--no-build", "--no-restore", "-c", "Release", "-m:1",
         "-p:EnableWindowsTargeting=true", "-p:RepositoryType=git", "-p:RepositoryCommit=" + commit,
         "-p:SourceRevisionId=" + commit, "-o", products_feed, *options], repo)


def pinned_assembly(pkg, filename, installed):
    with zipfile.ZipFile(plain(pkg)) as archive_file:
        data = archive_file.read("lib/net10.0/" + filename)
    h = hashlib.sha256(data).hexdigest()
    require(digest(installed) == h, f"{filename} differs from the packaged DLL")
    return h


def check_consumed(project, package):
    # Compare restored archive bytes as well as the resolved library path and ID.
    assets = load(project.parent / "obj/project.assets.json")
    require([Path(p) for p in assets["packageFolders"]] == [packages], "Unexpected NuGet cache")
    library, = [entry for entry in assets["libraries"].values() if entry["type"] == "package"
                and entry["path"].replace("/", ".").lower() + ".nupkg" == package.name.lower()]
    cache = packages / library["path"]
    pack_file, = list(cache.glob("*.nupkg"))
    require(digest(pack_file) == digest(package), "Restored package bytes differ")
    require(load(cache / ".nupkg.metadata")["contentHash"] == library["sha512"], "Wrong NuGet library")
    return fingerprint(package)


def build_lib():
    repo = prepare_source("PixieLib")
    if not (work / "lib-managed.json").exists():
        managed_lib(repo)
    managed = load(work / "lib-managed.json")
    require(managed["artifact"] == fingerprint(products_feed / "PixieLib.0.2.1.nupkg"), "Modified PixieLib")
    native_lib(repo)


def managed_lib(repo):
    config = feed_config()
    managed = repo / "dotnet"
    build(managed / "PixieLib.slnx", config)
    checks = []
    for tfm, entry in (("net10.0", "PixieLib.Tests.dll"), ("net481", "PixieLib.Tests.exe")):
        binary = managed / "PixieLib.Tests/bin/Release" / tfm / entry
        text = run([dotnet, binary] if tfm == "net10.0" else [binary], managed)
        require("all checks passed" in text.lower(), text[-150:])
        checks.append(fingerprint(binary))
    pack(managed, managed / "PixieLib/PixieLib.csproj")
    nupkg = plain(products_feed / "PixieLib.0.2.1.nupkg")
    dll = pinned_assembly(nupkg, "PixieLib.dll", managed / "PixieLib/bin/Release/net10.0/PixieLib.dll")
    receipt(work / "lib-managed.json", {"source": load(work / "source.json")["PixieLib"],
        "artifact": fingerprint(nupkg), "assembly": dll, "tests": checks})


def native_lib(repo):
    setup_native()
    glm = plain(workspace / "PixieEngine/external/glm")
    b = work / "lib-cpp"
    run(["cmake", "-S", repo / "cpp", "-B", b, "-G", "NMake Makefiles",
         "-DCMAKE_BUILD_TYPE=Release", "-DPIXIE_BUILD_TESTS=ON",
         "-DCMAKE_POLICY_DEFAULT_CMP0141=NEW", "-DCMAKE_MSVC_DEBUG_INFORMATION_FORMAT=Embedded",
         "-DFETCHCONTENT_FULLY_DISCONNECTED=ON", "-DFETCHCONTENT_SOURCE_DIR_PIXIE_GLM=" + glm.as_posix()])
    run(["cmake", "--build", b, "--config", "Release"])
    run(["ctest", "--test-dir", b, "-C", "Release", "--output-on-failure", "--no-tests=error",
         "--output-junit", work / "lib-native.xml"])
    receipt(work / "lib.json", {**load(work / "lib-managed.json"), "native":fingerprint(work / "lib-native.xml"),
        "glmSource":load(work / "source.json")["PixieEngine"]["commit"]})


def build_inspector():
    repo = prepare_source("PixieInspector")
    config = feed_config()
    project = repo / "PixieInspector/PixieInspector.csproj"
    solution = repo / "PixieInspector.slnx"
    build(solution, config, "-warnaserror")
    checks = []
    for host in ("TuxHost", "TerminalHost"):
        assembly = repo / "hosts" / host / "bin/Release/net10.0" / (host + ".dll")
        text = run([dotnet, assembly] + (["--dump"] if host == "TerminalHost" else []), repo)
        require(bool(text), f"Empty {host} report")
        checks.append(fingerprint(assembly))
    pack(repo, solution)
    required = ["PixieInspector", "PixieInspector.Avalonia", "PixieInspector.ImGui",
                "PixieInspector.WinForms", "PixieInspector.Wpf"]
    archives = [fingerprint(products_feed / f"{name}.0.4.0.nupkg") for name in required]
    lib = check_consumed(project, products_feed / "PixieLib.0.2.1.nupkg")
    require(lib == load(work / "lib-managed.json")["artifact"], "Inspector used the wrong Lib")
    receipt(work / "inspector.json", {"source":load(work / "source.json")["PixieInspector"],
            "consumed": [lib], "artifacts":archives, "tests":checks})



def editor_options(sdk):
    doc = load(sdk / "sdk.json")
    require(doc["features"]["managedBindingInputs"] and doc["distributionClass"] == "public",
            "A public SDK with managed inputs is required")
    options = ["-p:OS=Windows_NT", "-p:PixieBuildSdkRoot=" + str(sdk),
               "-p:PixieBuildSdkCatalogSha256=" + digest(sdk / "sdk.json"),
               "-p:PixieDevelopmentTools=false", "-p:PixieInspectorPackageVersion=0.4.0"]
    for key, path in {"Binding": "bindings/dotnet/PixieCapi.cs",
                      "Props": "bindings/dotnet/NativeApiVersion.props",
                      "Metadata": "bindings/dotnet/NativeApiVersion.cs", "Header": "include/pixie_capi.h"}.items():
        pin, = [e for e in doc["files"] if e["path"] == path]
        require(digest(sdk / path) == pin["sha256"], "SDK binding input changed")
        options.append("-p:PixieBuildSdk" + key + "Sha256=" + pin["sha256"])
    return options


def installed_assemblies(project, editor):
    consumed = []
    for name, version in (("PixieLib", "0.2.1"), ("PixieInspector", "0.4.0"), ("PixieInspector.ImGui", "0.4.0")):
        package = products_feed / (name + "." + version + ".nupkg")
        consumed.append(check_consumed(project, package))
        filename = name + ".dll"
        pinned_assembly(package, filename, editor / filename)
    inspector = load(work / "inspector.json")
    require(consumed[:1] == inspector["consumed"] and all(a in inspector["artifacts"] for a in consumed[1:]),
            "Mixed Editor package set")
    return consumed


def glfw_host(repo, sdk):
    # AppContainer cannot start the hard-coded Windows PowerShell 5.1 host.
    # Run the unmodified project verifier under isolated PowerShell 7, then
    # bind its output to the original target and recheck both inputs in MSBuild.
    def alias(path):
        return "V:\\" + str(plain(path).relative_to(lab))
    catalog = digest(sdk / "sdk.json")
    script = repo / "eng/VerifySdkGlfw.ps1"
    value = run([inputs / "pwsh/pwsh.exe", "-NoProfile", "-NonInteractive", "-File", alias(script),
                 "-SdkRoot", alias(sdk), "-CatalogSha256", catalog, "-Profile", "authoring",
                 "-Configuration", "Release"])
    require(value == digest(sdk / "profiles/authoring/Release/bin/glfw3.dll"), "SDK GLFW verification failed")
    original = plain(repo / "src/Glfw.targets").read_text(encoding="utf8")
    target = original[original.index('  <Target Name="VerifyPixieEditorGlfw"'):]
    target = target[:target.index("</Target>") + len("</Target>")]
    require(target.count("<Exec ") == 1 and "VerifySdkGlfw.ps1" in target, "Review changed verifier")
    substitute = (f'<PropertyGroup><_PixieGlfwSha256>{value}</_PixieGlfwSha256></PropertyGroup>\n'
                  f'    <VerifyFileHash File="$(PixieBuildSdkRoot)/sdk.json" Hash="{catalog}" />\n'
                  f'    <VerifyFileHash File="$(_PixieGlfwDll)" Hash="{value}" />')
    xml = "<Project>\n" + target[:target.index("<Exec ")] + substitute + target[target.index("</Exec>") + 7:] + "\n</Project>"
    override = work / ("Glfw-" + catalog[:16] + ".targets")
    if not override.exists():
        override.write_text(xml, encoding="utf8")
    require(plain(override).read_text(encoding="utf8") == xml, "Verifier transport changed")
    receipt(override.with_suffix(".json"), {"verifier": digest(script), "target": digest(override),
                                           "catalogSha256": catalog, "glfwSha256": value})
    return "-p:CustomAfterMicrosoftCommonTargets=" + str(override)



def build_editor(preflight=False):
    repo = prepare_source("PixieEditor")
    if preflight:
        tmp = work / "pre-editor"
        if not tmp.exists():
            shutil.copytree(repo, tmp)
        repo = plain(tmp)
    sdk = stable / "pixie-sdk" if preflight else candidate_sdk
    flags = [*editor_options(sdk), glfw_host(repo, sdk)]
    config = feed_config()
    project = repo / "src/PixieEditor.csproj"
    folder = mkdir(work / ("preflight" if preflight else "published"))
    build(project, config, *flags, publish=folder)
    consumed = installed_assemblies(project, folder)
    provider, = [p for p in folder.rglob("glfw3.dll") if p.parent == folder or "win-x64" in p.parts]
    require(digest(provider) == digest(sdk / "profiles/authoring/Release/bin/glfw3.dll"), "Wrong GLFW")
    checks = []
    for part in ("folder-browser", "project-assets"):
        suite, = list((repo / "tests" / part).glob("*.csproj"))
        build(suite, config, *flags)
        binary = suite.parent / "bin/Release/net10.0" / (suite.stem + ".dll")
        text = run([dotnet, binary], suite.parent)
        require("pass" in text.lower(), "Empty or unsuccessful Editor tests")
        checks.append(fingerprint(binary))
    if preflight:
        return
    editor_probe(folder, sdk, work / "candidate-editor.json")
    archive_path = work / "PixieEditor.zip"
    if not archive_path.exists():
        archive(folder, archive_path)
    receipt(work / "editor.json", {"source": load(work / "source.json")["PixieEditor"],
            "artifact": fingerprint(archive_path), "consumed": consumed,
            "sdk": sdk_selection(sdk), "tests": checks, "glfw": fingerprint(provider)})


def hidden_scene():
    setup_native()
    repo = prepare_source("PixieEditor")
    suite = repo / "tests/independent-scenes/PixieEditor.IndependentSceneTests.csproj"
    require("GLFW.WindowHint(GLFW.GLFW_VISIBLE, GLFW.GLFW_FALSE)" in plain(suite.parent / "Program.cs")
            .read_text(encoding="utf8"), "Hidden window required")
    build(suite, feed_config(), *editor_options(candidate_sdk), glfw_host(repo, candidate_sdk))
    binary = suite.parent / "bin/Release/net10.0" / (suite.stem + ".dll")
    scratch = scratch_path()
    toolchain = work / "embedded.cmake"
    content = "set(CMAKE_MSVC_DEBUG_INFORMATION_FORMAT Embedded)\nset(CMAKE_POLICY_DEFAULT_CMP0141 NEW)\n"
    if not toolchain.exists():
        toolchain.write_text(content, encoding="utf8")
    require(plain(toolchain).read_text(encoding="utf8") == content, "Wrong debug information format")
    env = dict(os.environ, TEMP=scratch, TMP=scratch, CMAKE_GENERATOR="NMake Makefiles",
               CMAKE_TOOLCHAIN_FILE=toolchain.as_posix())
    text = run([dotnet, binary, "independent", candidate_sdk, digest(candidate_sdk / "sdk.json"),
                str(Path(scratch) / "scene")], suite.parent, env=env)
    require("PASS " in text, "No hidden scene output")
    receipt(work / "hidden-scene.json", {"binary": fingerprint(binary), "passed": text.count("PASS ")})



def laboratory_file(path):
    return {"path": path.relative_to(lab).as_posix(), "size": path.stat().st_size, "sha256": digest(path)}


def validate_archive(file, root):
    expected = {f.relative_to(root).as_posix(): f for f in root.rglob("*") if f.is_file()}
    with zipfile.ZipFile(plain(file)) as z:
        require(len(z.namelist()) == len(expected) and set(z.namelist()) == set(expected), "Wrong payload set")
        for key, location in expected.items():
            with z.open(key) as stream:
                require(hashlib.file_digest(stream, "sha256").hexdigest() == digest(location), key)


def stage_sdk(origin):
    require(re.fullmatch("[a-z][a-z0-9-]{0,12}", origin) and origin != attempt, "Invalid engine origin")
    previous = plain(work.parent / origin)
    require(load(previous / "source.json")["PixieEngine"] == load(work / "source.json")["PixieEngine"],
            "Different SDK source")
    source = prepare_source("PixieEngine")
    if not candidate_sdk.exists():
        stage = work / ("sdk-" + uuid.uuid4().hex)
        shutil.copytree(plain(previous / "sdk"), stage)
        stage.rename(candidate_sdk)
    details = json.loads(run([python, "-B", source / "scripts/sdk/verify_sdk.py", candidate_sdk,
                             "--complete", "--query-runtime"]))
    require(details["profileCount"] == 3 and
            details["manifestSha256"] == digest(previous / "sdk/sdk.json"), "SDK transport changed")
    receipt(work / "sdk-verified.json", details)


def import_engine(origin):
    # Explicit byte-for-byte reuse only. A completed native build may be shared
    # across isolated managed attempts if the exact source and tool receipts match.
    require(re.fullmatch("[a-z][a-z0-9-]{0,12}", origin) and origin != attempt, "Invalid engine origin")
    previous = plain(work.parent / origin)
    source = prepare_source("PixieEngine")
    setup_native()
    prior = load(previous / "engine.json")
    require(prior["source"] == load(work / "source.json")["PixieEngine"]
            and load(previous / "native-tools-nmake.json") == load(work / "native-tools-nmake.json"),
            "Native source or toolchain drift")
    for pin in [prior["artifact"], *prior["checks"]]:
        path = plain(previous / pin["path"])
        require(path.is_relative_to(previous) and digest(path) == pin["sha256"] and
                path.stat().st_size == pin["size"], "Engine artifact mismatch")
        out = work / pin["path"]
        if not out.exists():
            shutil.copyfile(path, out)
        require(fingerprint(out) == pin, "Copy changed")
    validate_archive(work / "PixieEngine.zip", previous / "sdk")
    if not candidate_sdk.exists():
        stage = work / ("sdk-" + uuid.uuid4().hex)
        shutil.copytree(previous / "sdk", stage)
        stage.rename(candidate_sdk)
    validate_archive(work / "PixieEngine.zip", candidate_sdk)
    selection = sdk_selection(candidate_sdk)
    details = json.loads(run([python, "-B", source / "scripts/sdk/verify_sdk.py", candidate_sdk,
                             "--complete", "--query-runtime"]))
    require(details["profileCount"] == 3 and selection == prior["sdk"]
            and details["manifestSha256"] == selection["manifestSha256"], "Invalid imported SDK")
    receipt(work / "sdk-verified.json", details)
    receipt(work / "engine.json", {**prior, "importedFrom": laboratory_file(previous / "engine.json")})


def locations(generation):
    if generation == "A":
        return stable / "pixie-editor", stable / "pixie-sdk", work / "consumer-v4/baseline-sdk-consumer.exe", "stable"
    require(generation == "B", "Unknown generation")
    return work / "published", candidate_sdk, work / "consumer/baseline-sdk-consumer.exe", "candidate"


def probe_command(generation, editor, sdk, pins):
    return [dotnet, work / "probe/bin/Release/net10.0/Probe.dll", editor, sdk,
            pins["sdkId"], pins["sdkBuildId"], pins["manifestSha256"], generation]


def fresh(generation):
    editor, sdk, exe, prefix = locations(generation)
    if generation == "A":
        verify_stable()
    else:
        validate_archive(work / "PixieEngine.zip", sdk)
        validate_archive(work / "PixieEditor.zip", editor)
        installed_assemblies(work / "src/PixieEditor/src/PixieEditor.csproj", editor)
    pinned = load(work / (prefix + "-editor.json"))
    consumer_receipt = work / (prefix + "-consumer.json")
    require(digest(exe) == load(consumer_receipt)["consumer"], "SDK consumer changed")
    require(pinned["manifestSha256"] == digest(sdk / "sdk.json"), "SDK selection changed")
    for name, sha in pinned["assemblies"].items():
        require(digest(editor / (name + ".dll")) == sha, name)
    require(digest(sdk / "profiles/authoring/Release/bin/pixie.dll") == pinned["engineSha256"], "Changed SDK")
    require(digest(exe.parent / "pixie.dll") == pinned["engineSha256"], "Stale runtime")
    observed = json.loads(run(probe_command(generation, editor, sdk, pinned)))
    require(observed == pinned, "Different effective Editor binding")
    inspect_consumer(sdk, exe, consumer_receipt)
    result = {"generation": generation, "sdk": sdk_selection(sdk), "editor": observed,
              "consumer": load(consumer_receipt)}
    print("PROBE " + json.dumps(result, separators=(",", ":")), flush=True)
    return result



def running_consumer(editor, sdk, live, requested, directory):
    selector, marker = directory / "selector", directory / "ready"
    selector.write_text(live["manifestSha256"], encoding="ascii")
    command = [*probe_command("B", editor, sdk, live), selector, marker]
    child = sp.Popen(list(map(str, command)), cwd=directory, stdin=sp.PIPE, stdout=sp.PIPE,
                     stderr=sp.PIPE, text=True, creationflags=sp.CREATE_NO_WINDOW)
    try:
        limit = time.monotonic() + 60
        while (not marker.exists() or not marker.stat().st_size) and child.poll() is None and time.monotonic() < limit:
            time.sleep(0.05)
        require(plain(marker).read_text(encoding="ascii") == str(child.pid), "No live consumer")
        replacement = directory / "rollback"
        replacement.write_text(requested["manifestSha256"], encoding="ascii")
        replacement.replace(selector)
        stdout, stderr = child.communicate(input="observe\n", timeout=60)
        require(child.returncode == 0, stderr)
        observed = json.loads(stdout)
        require(observed["pid"] == child.pid and observed["stillLoaded"] and
                observed["observed"] == live["manifestSha256"] != observed["requested"] ==
                requested["manifestSha256"] and observed["contract"] == live["contract"] and
                observed["assemblies"] == live["assemblies"] and
                observed["engineSha256"] == live["engineSha256"], "Inconclusive stale-process observation")
        return {"command": list(map(str, command)), "afterSelectionChange": observed,
                "admission": "rejected-still-bound-to-B"}
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()


def reject_mixed(editor, sdk, exe, prior, live, folder, project):
    old_editor, old_sdk, old_exe, _ = locations("A")
    require(live["contract"] == "Editor/2:Inspector/2:Lib/2", "Generation B contract absent")
    failures = {}
    for name in ("PixieLib", "PixieInspector"):
        d = mkdir(folder / name)
        for key, h in live["assemblies"].items():
            src = (old_editor if key == name else editor) / (key + ".dll")
            require(digest(src) == (prior if key == name else live)["assemblies"][key], "Source drift")
            shutil.copyfile(src, d / src.name)
        report = json.loads(run(probe_command("B", d, sdk, live), expected=41))
        require(report["rejected"] == "incompatible-managed-contract" and
                report["assemblies"] == {**live["assemblies"], name: prior["assemblies"][name]}
                and name.lower() in report["reason"].lower(), "Unexpected rejection")
        failures[name] = report
    report = json.loads(run(probe_command("B", editor, old_sdk, live), expected=42))
    require(report["rejected"] == "incompatible-sdk" and report["observed"] == prior["manifestSha256"]
            and report["expected"] == live["manifestSha256"], "Stale SDK accepted")
    failures["editorSdk"] = report
    mixed = mkdir(folder / "consumer")
    shutil.copyfile(exe, mixed / exe.name)
    for dll in old_exe.parent.glob("*.dll"):
        shutil.copyfile(plain(dll), mixed / dll.name)
    identity = json.loads(run([mixed / exe.name], mixed))
    require(identity["headerBuildId"] == live["sdkBuildId"] != prior["sdkBuildId"] ==
            identity["sdk"]["sdkBuildId"] and identity["sdk"]["sdkId"] == prior["sdkId"] and
            Path(identity["runtimePath"]) == mixed / "pixie.dll" and
            digest(mixed / "pixie.dll") == prior["engineSha256"], "Invalid SDK crossover")
    failures["sdkConsumer"] = {"admission": "rejected-header-provider-mismatch", "identity": identity}
    failures["staleProcess"] = running_consumer(editor, sdk, live, prior, folder)
    # Check package bytes independently even when package version and public API match.
    original = products_feed / "PixieInspector.0.4.0.nupkg"
    substituted = folder / original.name
    shutil.copyfile(original, substituted)
    with zipfile.ZipFile(substituted, "a") as z:
        z.writestr("different-candidate.txt", "This is a different package despite its matching version.")
    try:
        check_consumed(project, substituted)
    except RuntimeError as error:
        require(str(error) == "Restored package bytes differ", error)
    else:
        raise RuntimeError("Accepted a different package with the same identity")
    failures["sameVersion"] = {"actual": laboratory_file(original), "other": laboratory_file(substituted),
                               "rejected": "restored archive differs"}
    return failures


def boundary_preflight(origin):
    # Diagnostic only. Acceptance repeats every observation on the complete SDK.
    require(re.fullmatch("[a-z][a-z0-9-]{0,12}", origin), "Invalid attempt")
    previous = plain(work.parent / origin)
    require(load(previous / "source.json")["PixieEngine"] == load(work / "source.json")["PixieEngine"],
            "Different Engine source")
    editor = plain(work / "preflight")
    sdk = previous / "u-aR"
    exe = previous / "consumer-unit/baseline-sdk-consumer.exe"
    prior = load(work / "stable-editor.json")
    live = json.loads(run(probe_command("B", editor, sdk, sdk_selection(sdk))))
    folder = mkdir(work / ("pre-boundary-" + uuid.uuid4().hex[:12]))
    project = work / "pre-editor/src/PixieEditor.csproj"
    result = reject_mixed(editor, sdk, exe, prior, live, folder, project)
    receipt(folder / "preliminary.json", result)



def audit_checkout(name, exported):
    node = load(work / "source.json")[name]
    repo = selected_repo(name, node)
    source = work / ("source-" + uuid.uuid4().hex + ".zip")
    git(repo, "archive", "--format=zip", "--output", source, node["commit"])
    locks, count = [], 0
    checked_folders = {plain(exported)}
    try:
        with zipfile.ZipFile(plain(source)) as z:
            require(z.comment.decode("ascii") == node["commit"], "Unexpected archive revision")
            for member in z.infolist():
                if member.is_dir():
                    continue
                file = exported / member.filename
                require(file.is_relative_to(exported) and ".." not in file.parts, file)
                if file.parent not in checked_folders:
                    checked_folders.add(plain(file.parent))
                require(not file.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT, file)
                with z.open(member) as stream:
                    expected = hashlib.file_digest(stream, "sha256").hexdigest()
                actual = raw_hash(file)
                if actual != expected:
                    # Only generated NuGet locks have a separate restore step.
                    require(file.name == "packages.lock.json", f"Changed exported source: {file}")
                    locks.append({"path": member.filename, "inGit": expected, "afterRestore": actual})
                count += 1
    finally:
        source.unlink()
    return {"source": node, "filesChecked": count, "regeneratedLocks": locks}


def audit_restores():
    feed_config()
    rows = {}
    third_party = {f["package"]: f for f in load(inputs / "third-party.json")["files"]}
    for path in (work / "src").rglob("obj/project.assets.json"):
        assets = load(path)
        require([Path(p) for p in assets["packageFolders"]] == [packages], "Unexpected NuGet cache")
        for lib in assets["libraries"].values():
            if lib["type"] != "package":
                continue
            key = lib["path"]
            if key in rows:
                require(rows[key]["contentHash"] == lib["sha512"], "Transitive package drift")
                continue
            folder = plain(packages / key)
            cached, = list(folder.glob("*.nupkg"))
            info = load(folder / ".nupkg.metadata")
            if key.startswith("pixie"):
                expected = products_feed / cached.name
                expected_hash = digest(expected)
            else:
                entry = third_party[key]
                expected = inputs / "ThirdParty" / entry["name"]
                expected_hash = entry["sha256"]
                require(entry["contentHash"] == lib["sha512"], "Transitive NuGet hash mismatch")
            require(Path(info["source"]) == expected.parent and info["contentHash"] == lib["sha512"] and
                    digest(cached) == expected_hash, "Unexpected restore source or package: " + key)
            rows[key] = {"contentHash": lib["sha512"], "package": laboratory_file(expected)}
    return {"resolved": rows, "locks": [laboratory_file(p) for p in sorted((work / "src").rglob("packages.lock.json"))]}


def generation_manifest(generation):
    a = generation == "A"
    editor, sdk, exe, prefix = locations(generation)
    src = load(work / ("stable-source.json" if a else "source.json"))
    probes = {kind: laboratory_file(work / (prefix + "-" + kind + ".json")) for kind in ("editor", "consumer")}
    required = {"PixieLib": [], "PixieInspector": ["PixieLib"], "PixieEngine": [],
                "PixieEditor": ["PixieLib", "PixieInspector", "PixieEngine"]}
    data = {}
    for name in products:
        node = src[name]
        tests = []
        if a:
            if name in ("PixieEngine", "PixieEditor"):
                root = sdk if name == "PixieEngine" else editor
                archive_file = work / (name + "-stable.zip")
                if not archive_file.exists():
                    archive(root, archive_file)
                validate_archive(archive_file, root)
                artifacts = [archive_file]
            else:
                artifacts = [lab / key for key in node["packages"]]
            tests.append(laboratory_file(work / "stable-pins.json"))
        else:
            record = load(work / (name[5:].lower() + ".json"))
            require(record["source"] == node, "Different source revision: " + name)
            packages_or_archive = record["artifacts"] if name == "PixieInspector" else [record["artifact"]]
            artifacts = []
            for item in packages_or_archive:
                path = work / item["path"]
                require(fingerprint(path) == item, "Artifact changed: " + str(path))
                if path.suffix == ".nupkg":
                    require(package_revision(path) == node["commit"], "NuGet source changed")
                artifacts.append(path)
            items = list(record.get("tests", record.get("checks", [])))
            if name == "PixieLib":
                items.append(record["native"])
            for item in items:
                path = work / item["path"]
                require(fingerprint(path) == item, "Test output changed: " + str(path))
                tests.append(laboratory_file(path))
        if name == "PixieEngine":
            tests.append(probes["consumer"])
        else:
            tests.append(probes["editor"])
        consumed = [item for parent in required[name] for item in data[parent]["artifacts"]
                    if parent != "PixieInspector" or
                    not any(f"pixieinspector.{other}." in Path(item["path"]).name.lower()
                            for other in ("avalonia", "wpf", "winforms"))]
        data[name] = {"id": name, "commit": node["commit"], "tree": node["tree"],
                      "artifacts": [laboratory_file(p) for p in artifacts],
                      "requires": required[name], "consumed": consumed, "tests": tests}
    return {"projects": list(data.values()), "sdk": sdk_selection(sdk), "probes": probes,
            "sdkRoot": sdk.relative_to(lab).as_posix(), "editorRoot": editor.relative_to(lab).as_posix(),
            "consumerExe": exe.relative_to(lab).as_posix()}


def archive_generation_a():
    stable_sources()
    fresh("A")
    return receipt(work / "generation-a.json", generation_manifest("A"))



def unit_arguments(origin):
    result = []
    for part in ("u-aR", "u-aD", "u-sR"):
        result.extend(["--unit", plain(origin / part)])
    return result


def integrate_refs(previous, suffix):
    require(re.fullmatch("[a-z][a-z0-9-]{0,30}", suffix), "Invalid integrated branch")
    ref = "refs/heads/base/" + suffix
    nodes = {}
    for name, node in load(previous / "source.json").items():
        require(name in products, name)
        repo = plain(lab / "GitRemotes" / (name + ".git"))
        require(not (repo / "objects/info/alternates").exists(), "Linked Git objects")
        head = git(repo, "rev-parse", "--verify", ref)
        require(re.fullmatch("[a-f0-9]{40}", head), "Unexpected integration commit")
        git(repo, "merge-base", "--is-ancestor", node["commit"], head)
        tree = git(repo, "rev-parse", head + "^{tree}")
        require(tree == node["tree"], "Integration changed the tree. A fresh candidate build is mandatory.")
        nodes[name] = {**node, "integratedFrom": node["commit"], "integratedRef": ref, "commit": head}
    require(set(nodes) == set(products), "Incomplete integrated set")
    receipt(work / "source.json", nodes)


def repackage_engine(previous):
    setup_native()
    prior = load(previous / "engine.json")
    cache = previous
    if "importedFrom" in prior:
        p = prior["importedFrom"]
        path = plain(lab / p["path"])
        require(laboratory_file(path) == p and path.parent.parent == work.parent, "Unknown native cache")
        cache = path.parent
    node = load(work / "source.json")["PixieEngine"]
    require(prior["source"]["commit"] == node["integratedFrom"] and
            node["tree"] == load(cache / "source.json")["PixieEngine"]["tree"] and
            load(cache / "native-tools-nmake.json") == load(work / "native-tools-nmake.json"),
            "Integrated SDK cache changed")
    source = prepare_source("PixieEngine")
    # Recheck the exact build inputs against the newly integrated Git object,
    # then run that object's SDK composer and verifier on the retained native units.
    audit_checkout("PixieEngine", cache / "src/PixieEngine")
    if not candidate_sdk.exists():
        run([python, "-B", source / "scripts/sdk/assemble_sdk.py", "compose",
             *unit_arguments(cache), "--output", candidate_sdk])
    validate_archive(previous / "PixieEngine.zip", candidate_sdk)
    details = json.loads(run([python, "-B", source / "scripts/sdk/verify_sdk.py", candidate_sdk,
                             "--complete", "--query-runtime"]))
    selection = sdk_selection(candidate_sdk)
    require(details["profileCount"] == 3 and selection == prior["sdk"] and
            details["manifestSha256"] == selection["manifestSha256"], "Integrated SDK mismatch")
    receipt(work / "sdk-verified.json", details)
    checks = []
    for config in ("Release", "Debug"):
        folder = plain(cache / "bin-a" / config)
        for file in ("pixie.dll", "glfw3.dll"):
            require(digest(folder / file) == digest(candidate_sdk / "profiles/authoring" / config / "bin" / file),
                    "Runtime differs from SDK")
        for name in ("runtime-tests", "independent-destinations-tests", "lighting-tests"):
            binary = plain(folder / (name + ".exe"))
            scratch = scratch_path()
            result = run([binary], folder, env=dict(os.environ, TEMP=scratch, TMP=scratch))
            output = work / f"engine-{name}-{config}.json"
            receipt(output, {"binary": laboratory_file(binary), "exitCode": 0,
                             "observed": hashlib.sha256(result.encode()).hexdigest()})
            checks.append(fingerprint(output))
    target = work / "PixieEngine.zip"
    if not target.exists():
        archive(candidate_sdk, target)
    require(fingerprint(target) == prior["artifact"], "Integrated archive changed")
    receipt(work / "engine.json", {"source": node, "sdk": selection, "artifact": fingerprint(target),
                                   "checks": checks, "computedFrom": laboratory_file(cache / "engine.json")})


def integrated(origin, suffix):
    require(re.fullmatch("[a-z][a-z0-9-]{0,12}", origin) and origin != attempt, "Invalid previous attempt")
    previous = plain(work.parent / origin)
    qualification = load(previous / "qualification.json")
    require(qualification["source"] == laboratory_file(previous / "source.json"), "Candidate changed")
    integrate_refs(previous, suffix)
    stable_test()
    if not (work / "lib.json").exists():
        build_lib()
    if not (work / "inspector.json").exists():
        build_inspector()
    if not (work / "engine.json").exists():
        repackage_engine(previous)
    if not (work / "candidate-consumer.json").exists():
        consumer()
    if not (work / "editor.json").exists():
        build_editor()
    if not (work / "hidden-scene.json").exists():
        hidden_scene()
    verify()



def source_report():
    reports = {}
    for name in products:
        export = prepare_source(name)
        reports[name] = audit_checkout(name, export)
    return {"checkouts": reports, "restores": audit_restores()}


def command_index():
    directory = work / "commands.json"
    if directory.exists():
        for entry in load(directory):
            require(laboratory_file(lab / entry["receipt"]["path"]) == entry["receipt"] and
                    laboratory_file(lab / entry["output"]["path"]) == entry["output"], "Command log changed")
        return laboratory_file(directory)
    paths = [logs]
    native = load(work / "engine.json")
    for key in ("importedFrom", "computedFrom"):
        if key in native:
            paths.append(plain(lab / native[key]["path"]).parent / "logs")
    index = []
    for folder in paths:
        for path in sorted(folder.glob("*.json")):
            doc = load(path)
            log = laboratory_file(path.with_suffix(".log"))
            require(doc["sha256"] == log["sha256"], "Command output changed")
            index.append({"receipt": laboratory_file(path), "output": log, "exitCode": doc["exitCode"]})
    require(index, "No command records")
    receipt(directory, index)
    return laboratory_file(directory)


def verify():
    a = archive_generation_a()
    live = fresh("B")
    b = generation_manifest("B")
    require(a["sdk"]["sdkBuildId"] != b["sdk"]["sdkBuildId"], "No distinct native generations")
    require(live["editor"]["contract"] == "Editor/2:Inspector/2:Lib/2", "Missing candidate contract")
    audits = source_report()
    receipt(work / "source-audit.json", audits)
    require(load(work / "hidden-scene.json")["passed"] > 0, "Missing hidden Editor qualification")
    folder = mkdir(work / ("boundary-" + uuid.uuid4().hex[:12]))
    mixed = reject_mixed(work / "published", candidate_sdk, work / "consumer/baseline-sdk-consumer.exe",
                         load(work / "stable-editor.json"), live["editor"], folder,
                         work / "src/PixieEditor/src/PixieEditor.csproj")
    receipt(folder / "negative.json", mixed)
    fresh("A")
    summary = {"schemaVersion": 1, "attempt": attempt, "source": laboratory_file(work / "source.json"),
               "stableSource": laboratory_file(work / "stable-source.json"),
               "sourceAudit": laboratory_file(work / "source-audit.json"),
               "stableSnapshot": laboratory_file(stable / "snapshot.json"),
               "stableSnapshotId": load(work / "stable-pins.json")["snapshotId"],
               "generations": {"A": a, "B": b}, "commands": command_index(),
               "negative": laboratory_file(folder / "negative.json"),
               "hiddenScene": laboratory_file(work / "hidden-scene.json"),
               "recipe": [laboratory_file(recipe / file) for file in ("qualify.py", "Probe.cs")],
               "tools": laboratory_file(work / "native-tools-nmake.json")}
    output = work / "qualification.json"
    if output.exists():
        require(load(output)["generations"] == summary["generations"], "Requalification output drift")
        output = folder / "recheck.json"
    receipt(output, summary)
    print("QUALIFIED " + json.dumps(laboratory_file(output)), flush=True)



if __name__ == "__main__":
    require_container()
    supplied, attempt, stage, concurrency, *options = sys.argv[1:]
    require(re.fullmatch("[a-z][a-z0-9-]{0,12}", attempt), "Invalid attempt")
    jobs = int(concurrency)
    require(1 <= jobs <= 24 and Path(supplied).name == "VAW-Deployment-Lab", "Invalid lab arguments")
    lab = Path(supplied)
    require(Path(__file__).parent == lab / "BuildInputs/PixieRecipe", "Unexpected runner path")
    inputs = plain(lab / "BuildInputs")
    recipe = plain(inputs / "PixieRecipe")
    stable = plain(inputs / "Stable")
    workspace = plain(lab / "PixieEngineWorkspace")
    products = ("PixieLib", "PixieInspector", "PixieEngine", "PixieEditor")
    work = mkdir(lab / "Evidence/inside/pixie" / attempt)
    logs = mkdir(work / "logs")
    products_feed = mkdir(work / "products")
    candidate_sdk = work / "sdk"
    python = plain(inputs / "python/python.exe")
    dotnet_root = plain(inputs / "dotnet")
    dotnet = plain(dotnet_root / "dotnet.exe")
    gitexe = Path(os.environ["ProgramFiles"]) / "Git/cmd/git.exe"
    packages = mkdir(work / "nuget")
    os.environ.update({"NUGET_PACKAGES":str(packages), "DOTNET_ROOT":str(dotnet_root),
                       "DOTNET_MULTILEVEL_LOOKUP":"0", "NUGET_XMLDOC_MODE":"skip",
                       "DOTNET_CLI_USE_MSBUILD_SERVER":"0", "DOTNET_EnableDiagnostics":"0",
                       "MSBUILDDISABLENODEREUSE":"1", "UseSharedCompilation":"false",
                       "DOTNET_CLI_HOME":str(mkdir(work / "cli")), "NUGET_SCRATCH":str(mkdir(work / "ns"))})
    require(run([dotnet, "--version"]) == "10.0.403", "Unexpected .NET SDK")
    for action in (["Prepare","Stable","Lib","Inspector","Engine","Consumer","Editor","HiddenScene","Verify"]
                   if stage == "All" else [stage]):
        if action == "Prepare":
            coordinate()
        elif action == "Stable":
            stable_test()
        elif action == "ArchiveA":
            archive_generation_a()
        elif action == "Audit":
            receipt(work / ("audit-" + uuid.uuid4().hex[:12] + ".json"), source_report())
        elif action == "Engine":
            engine()
        elif action == "FinishEngine":
            setup_native()
            finish_engine(prepare_source("PixieEngine"), unit_arguments(work))
        elif action == "Configure":
            engine(preconfigure=True)
        elif action == "WarmTests":
            setup_native()
            for directory in ("n-aR", "n-aD"):
                warm_objects(plain(work / directory), tests=True)
        elif action == "Consumer":
            consumer()
        elif action == "ConsumerUnit":
            consumer(unit=True)
        elif action in ("EnginePreflight", "DebugPreflight"):
            setup_native()
            engine_tests("Release" if action == "EnginePreflight" else "Debug",
                         work / ("unit-test-" + uuid.uuid4().hex[:12] + ".xml"))
        elif action == "Lib":
            build_lib()
        elif action == "Inspector":
            build_inspector()
        elif action == "Editor":
            build_editor()
        elif action == "EditorPreflight":
            build_editor(preflight=True)
        elif action == "HiddenScene":
            hidden_scene()
        elif action == "Verify":
            verify()
        elif action == "ImportEngine":
            origin, = options
            import_engine(origin)
        elif action == "StageSdk":
            origin, = options
            stage_sdk(origin)
        elif action == "Integrated":
            origin, suffix = options
            integrated(origin, suffix)
        elif action == "BoundaryPreflight":
            origin, = options
            boundary_preflight(origin)
        elif action in ("ProbeA", "ProbeB"):
            fresh(action[-1])
        else:
            raise ValueError(action)
        print("Completed", action, attempt, flush=True)
