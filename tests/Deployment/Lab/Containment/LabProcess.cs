using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading.Tasks;

namespace Vaw.Lab
{
    // Test harness only. The initial process must carry the expected AppContainer
    // token before any code runs. Job lifetime includes all child processes.
    public static class LabProcess
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct Startup
        {
            public int cb;
            public IntPtr reserved, desktop, title;
            public int x, y, width, height, charsX, charsY, fill, flags;
            public short show, size;
            public IntPtr bytes, stdin, stdout, stderr, attributes;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct ProcessInfo { public IntPtr process, thread; public int pid, tid; }

        [StructLayout(LayoutKind.Sequential)]
        private struct Capabilities { public IntPtr sid, groups; public uint count, reserved; }

        [DllImport("userenv.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        static extern int DeriveAppContainerSidFromAppContainerName(string name, out IntPtr sid);
        [DllImport("userenv.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        static extern int CreateAppContainerProfile(string name, string display, string description, IntPtr capabilities, uint count, out IntPtr sid);
        [DllImport("advapi32.dll")] static extern IntPtr FreeSid(IntPtr sid);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool InitializeProcThreadAttributeList(IntPtr p, int n, uint flags, ref IntPtr size);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool UpdateProcThreadAttribute(IntPtr p, uint flags, IntPtr attr, IntPtr value, IntPtr size, IntPtr old, IntPtr outSize);
        [DllImport("kernel32.dll")] static extern void DeleteProcThreadAttributeList(IntPtr p);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CreateProcessW(string exe, StringBuilder args, IntPtr proc, IntPtr thread, bool inherit,
            uint flags, IntPtr environment, string cwd, ref Startup si, out ProcessInfo info);
        [DllImport("kernel32.dll", SetLastError = true)] static extern uint ResumeThread(IntPtr thread);
        [DllImport("kernel32.dll", SetLastError = true)] static extern uint WaitForSingleObject(IntPtr process, uint timeout);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetExitCodeProcess(IntPtr process, out uint code);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateJobObjectW(IntPtr attr, IntPtr name);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr job, int kind, IntPtr data, int size);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateJobObject(IntPtr job, uint code);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError = true)]
        static extern uint QueryDosDeviceW(string name, StringBuilder path, uint capacity);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError = true)]
        static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string file, uint access, uint share,
            IntPtr security, uint mode, uint flags, IntPtr template);
        [StructLayout(LayoutKind.Sequential)]
        struct FileInfoNative {
            public uint attributes, createdLo, createdHi, readLo, readHi, writtenLo, writtenHi, volume, sizeHigh, sizeLow,
                links, fileHigh, fileLow;
        }
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetFileInformationByHandle(
            Microsoft.Win32.SafeHandles.SafeFileHandle file, out FileInfoNative info);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool GetTokenInformation(IntPtr token, int kind, IntPtr buf, int n, out int size);

        public static string Sid(string name)
        {
            Marshal.ThrowExceptionForHR(DeriveAppContainerSidFromAppContainerName(name, out var sid));
            try { return new SecurityIdentifier(sid).Value; } finally { FreeSid(sid); }
        }

        public static string Device(string name)
        {
            var path = new StringBuilder(32768);
            if (QueryDosDeviceW(name, path, (uint)path.Capacity) == 0) {
                if (Marshal.GetLastWin32Error() == 2) return null;
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            return path.ToString();
        }

        public static void CheckGrantTree(string root)
        {
            var dirs = new Stack<string>();
            dirs.Push(root);
            while (dirs.Count != 0)
            {
                foreach (var entry in new DirectoryInfo(dirs.Pop()).EnumerateFileSystemInfos())
                {
                    if ((entry.Attributes & FileAttributes.ReparsePoint) != 0)
                        throw new InvalidDataException("Linked laboratory path " + entry.FullName);
                    if ((entry.Attributes & FileAttributes.Directory) != 0) { dirs.Push(entry.FullName); continue; }
                    using var handle = CreateFileW(@"\\?\" + entry.FullName, 0, 7, IntPtr.Zero, 3, 0x00200000, IntPtr.Zero);
                    Require(!handle.IsInvalid, "Open attributes of " + entry.FullName);
                    Require(GetFileInformationByHandle(handle, out var info), "Read link count of " + entry.FullName);
                    if (info.links != 1 || (info.attributes & 1024) != 0)
                        throw new InvalidDataException("Shared laboratory file " + entry.FullName);
                }
            }
        }

        public static string Register(string name)
        {
            int hr = CreateAppContainerProfile(name, name, "VAW isolated deployment qualification", IntPtr.Zero, 0, out var sid);
            if (hr == unchecked((int)0x800700b7)) return Sid(name);
            Marshal.ThrowExceptionForHR(hr);
            try { return new SecurityIdentifier(sid).Value; } finally { FreeSid(sid); }
        }

        private static void Require(bool ok, string label)
        {
            if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error(), label+" (Win32 "+Marshal.GetLastWin32Error()+")");
        }

        // Follow the Windows CRT escaping convention, including trailing slashes.
        private static string Quote(string text)
        {
            if (text.IndexOf('\0') >= 0) throw new ArgumentException("Invalid command argument");
            if (text.Length > 0 && text.IndexOfAny(new char[] { '"', ' ', '\t', '\n', '\r' }) < 0) return text;
            var s = new StringBuilder("\""); int slashes = 0;
            foreach (char c in text) {
                if (c == '\\') { ++slashes; continue; }
                s.Append('\\', c == '"' ? 2 * slashes + 1 : slashes).Append(c);
                slashes = 0;
            }
            return s.Append('\\', 2 * slashes).Append('"').ToString();
        }

        private static void VerifyToken(IntPtr process, string requested)
        {
            Require(OpenProcessToken(process, 8, out var token), "OpenProcessToken");
            IntPtr buf = Marshal.AllocHGlobal(8192);
            try {
                foreach (int kind in new[] { 29, 30, 31 }) {
                    Require(GetTokenInformation(token, kind, buf, 8192, out var size), "GetTokenInformation "+kind);
                    if ((kind == 29 && Marshal.ReadInt32(buf) != 1) ||
                        (kind == 30 && Marshal.ReadInt32(buf) != 0) ||
                        (kind == 31 && new SecurityIdentifier(Marshal.ReadIntPtr(buf)).Value != requested))
                        throw new InvalidOperationException("Unexpected isolation token or capability");
                }
            }
            finally { Marshal.FreeHGlobal(buf); CloseHandle(token); }
        }

        public sealed record Result(int ExitCode, int Pid, string StdOut, string StdErr, bool TimedOut, long ElapsedMs, string ContainerSid);
        public static Result Run(string sid, string exe, string[] args, string cwd, string[] environment, int timeoutSeconds, string input)
        {
            if (!OperatingSystem.IsWindows() || IntPtr.Size != 8) throw new PlatformNotSupportedException();
            var clock = Stopwatch.StartNew();
            using var stdin = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
            using var stdout = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
            using var stderr = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
            var si = new Startup {
                cb = Marshal.SizeOf<Startup>(), flags = 0x101, // STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW
                stdin = stdin.ClientSafePipeHandle.DangerousGetHandle(),
                stdout = stdout.ClientSafePipeHandle.DangerousGetHandle(),
                stderr = stderr.ClientSafePipeHandle.DangerousGetHandle()
            };
            var memory = new Stack<IntPtr>();
            IntPtr alloc(int size) { var q = Marshal.AllocHGlobal(size); memory.Push(q); return q; }
            void attr(int key, IntPtr address, int n) {
                Require(UpdateProcThreadAttribute(si.attributes, 0, (IntPtr)key, address, (IntPtr)n,
                    IntPtr.Zero, IntPtr.Zero), "UpdateProcThreadAttribute "+key);
            }
            var pi = new ProcessInfo();
            var job = CreateJobObjectW(IntPtr.Zero, IntPtr.Zero);
            Require(job != IntPtr.Zero, "CreateJobObject");
            bool initialized = false;
            try {
                // JOBOBJECT_EXTENDED_LIMIT_INFORMATION on x64. No breakaway.
                var limits = alloc(144);
                Marshal.Copy(new byte[144], 0, limits, 144);
                Marshal.WriteInt32(limits, 16, 0x2000); // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
                Require(SetInformationJobObject(job, 9, limits, 144), "SetInformationJobObject");
                IntPtr n = IntPtr.Zero;
                InitializeProcThreadAttributeList(IntPtr.Zero, 3, 0, ref n);
                si.attributes = alloc(n.ToInt32());
                Require(InitializeProcThreadAttributeList(si.attributes, 3, 0, ref n), "InitializeProcThreadAttributeList");
                initialized = true;
                var bytes = new byte[new SecurityIdentifier(sid).BinaryLength];
                new SecurityIdentifier(sid).GetBinaryForm(bytes, 0);
                var cap = new Capabilities { sid = alloc(bytes.Length) };
                Marshal.Copy(bytes, 0, cap.sid, bytes.Length);
                int len = Marshal.SizeOf<Capabilities>();
                var capabilities = alloc(len);
                Marshal.StructureToPtr(cap, capabilities, false);
                attr(0x20009, capabilities, len); // SECURITY_CAPABILITIES
                var handles = alloc(3 * IntPtr.Size);
                Marshal.Copy(new[] { si.stdin, si.stdout, si.stderr }, 0, handles, 3);
                attr(0x20002, handles, 3 * IntPtr.Size); // HANDLE_LIST
                var assignment = alloc(IntPtr.Size);
                Marshal.WriteIntPtr(assignment, job);
                attr(0x2000D, assignment, IntPtr.Size); // JOB_LIST
                var env = Encoding.Unicode.GetBytes(string.Join("\0", environment.OrderBy(s => s, StringComparer.OrdinalIgnoreCase)) + "\0\0");
                var envPtr = alloc(env.Length);
                Marshal.Copy(env, 0, envPtr, env.Length);
                var line = new StringBuilder(string.Join(" ", new[] { exe }.Concat(args).Select(Quote)));
                Require(CreateProcessW(exe, line, IntPtr.Zero, IntPtr.Zero, true, 0x08080404, envPtr, cwd, ref si, out pi), "CreateProcess");
                VerifyToken(pi.process, sid);
                stdin.DisposeLocalCopyOfClientHandle();
                stdout.DisposeLocalCopyOfClientHandle();
                stderr.DisposeLocalCopyOfClientHandle();
                var outTask = Task.Run(() => new StreamReader(stdout, Encoding.UTF8).ReadToEnd());
                var errTask = Task.Run(() => new StreamReader(stderr, Encoding.UTF8).ReadToEnd());
                var inTask = Task.Run(() => {
                    try {
                        if (!string.IsNullOrEmpty(input)) stdin.Write(Encoding.UTF8.GetBytes(input));
                    } catch (IOException) { /* child exited without reading */ }
                    finally { stdin.Dispose(); }
                });
                Require(ResumeThread(pi.thread) != uint.MaxValue, "ResumeThread");
                uint wait = WaitForSingleObject(pi.process, checked((uint)timeoutSeconds * 1000));
                Require(wait == 0 || wait == 258, "WaitForSingleObject");
                bool timedOut = wait == 258;
                Require(TerminateJobObject(job, 124), "TerminateJobObject");
                Require(WaitForSingleObject(pi.process, 5000) == 0, "Await child");
                Require(GetExitCodeProcess(pi.process, out var exit), "GetExitCodeProcess");
                if (!Task.WaitAll(new Task[] { outTask, errTask, inTask }, 15000)) throw new TimeoutException("Child pipe drain timed out");
                return new Result(timedOut ? 124 : unchecked((int)exit), pi.pid, outTask.Result, errTask.Result,
                    timedOut, clock.ElapsedMilliseconds, sid);
            }
            finally {
                CloseHandle(job);
                if (pi.process != IntPtr.Zero) CloseHandle(pi.process);
                if (pi.thread != IntPtr.Zero) CloseHandle(pi.thread);
                if (initialized) DeleteProcThreadAttributeList(si.attributes);
                while (memory.Count != 0) Marshal.FreeHGlobal(memory.Pop());
            }
        }
    }
}
