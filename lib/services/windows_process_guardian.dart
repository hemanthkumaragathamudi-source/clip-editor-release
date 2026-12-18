import 'dart:ffi' as ffi;
import 'dart:io';

/// Result of terminating an owned backend process tree.
class ProcessTerminationResult {
  final bool terminatedViaJobObject;
  final bool terminatedViaTaskkill;
  final bool terminatedViaDirectKill;
  final int? exitCode;

  const ProcessTerminationResult({
    this.terminatedViaJobObject = false,
    this.terminatedViaTaskkill = false,
    this.terminatedViaDirectKill = false,
    this.exitCode,
  });
}

/// Manages lifecycle and process-tree cleanup for an owned backend child process.
///
/// On Windows, attaches the child process to a Win32 Job Object configured with
/// `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` so that both the Python server and any
/// FFmpeg child processes it spawns are guaranteed to terminate if the host
/// application exits or crashes.
abstract class ProcessTreeGuardian {
  /// Attaches [process] to an OS process-tree guard if supported.
  /// Returns `true` when kernel-level job binding succeeded.
  bool attachProcess(Process process);

  /// Terminates the guarded process (and all descendant processes) and awaits exit.
  Future<ProcessTerminationResult> terminateAndWait(
    Process process, {
    Duration exitTimeout = const Duration(seconds: 3),
  });
}

typedef ProcessTreeTaskkillRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Default Windows/POSIX implementation of [ProcessTreeGuardian].
class WindowsProcessGuardian implements ProcessTreeGuardian {
  static const int _jobObjectExtendedLimitInformation = 9;
  static const int _jobObjectLimitKillOnJobClose = 0x00002000;
  static const int _processSetQuota = 0x0100;
  static const int _processTerminate = 0x0001;
  static const int _heapZeroMemory = 0x00000008;
  static const int _extendedLimitInfoSizeX64 = 144;
  static const int _limitFlagsOffset = 16;

  final bool _enableWin32JobObject;
  final ProcessTreeTaskkillRunner? _taskkillRunner;

  int _jobHandle = 0;

  WindowsProcessGuardian({
    bool? enableWin32JobObject,
    ProcessTreeTaskkillRunner? taskkillRunner,
  })  : _enableWin32JobObject = enableWin32JobObject ?? Platform.isWindows,
        _taskkillRunner = taskkillRunner;

  bool get hasActiveJobHandle => _jobHandle != 0;

  @override
  bool attachProcess(Process process) {
    if (!_enableWin32JobObject || !Platform.isWindows) {
      return false;
    }
    if (_jobHandle != 0) {
      return true;
    }

    final kernel32 = _Kernel32Bindings.instance;
    if (kernel32 == null) {
      return false;
    }

    int job = 0;
    int procHandle = 0;
    ffi.Pointer<ffi.Void> infoPtr = ffi.nullptr;
    final int heap = kernel32.getProcessHeap();

    try {
      job = kernel32.createJobObjectW(ffi.nullptr, ffi.nullptr);
      if (job == 0) {
        return false;
      }

      infoPtr = kernel32.heapAlloc(
        heap,
        _heapZeroMemory,
        _extendedLimitInfoSizeX64,
      );
      if (infoPtr == ffi.nullptr) {
        kernel32.closeHandle(job);
        return false;
      }

      // JOBOBJECT_EXTENDED_LIMIT_INFORMATION.BasicLimitInformation.LimitFlags
      // sits at byte offset 16 on both 32-bit and 64-bit Windows.
      ffi.Pointer<ffi.Uint32>.fromAddress(
        infoPtr.address + _limitFlagsOffset,
      ).value = _jobObjectLimitKillOnJobClose;

      final setOk = kernel32.setInformationJobObject(
        job,
        _jobObjectExtendedLimitInformation,
        infoPtr,
        _extendedLimitInfoSizeX64,
      );
      if (setOk == 0) {
        kernel32.closeHandle(job);
        return false;
      }

      procHandle = kernel32.openProcess(
        _processSetQuota | _processTerminate,
        0,
        process.pid,
      );
      if (procHandle == 0) {
        kernel32.closeHandle(job);
        return false;
      }

      final assigned = kernel32.assignProcessToJobObject(job, procHandle);
      kernel32.closeHandle(procHandle);
      procHandle = 0;

      if (assigned == 0) {
        kernel32.closeHandle(job);
        return false;
      }

      _jobHandle = job;
      job = 0;
      return true;
    } catch (_) {
      if (procHandle != 0) {
        kernel32.closeHandle(procHandle);
      }
      if (job != 0) {
        kernel32.closeHandle(job);
      }
      return false;
    } finally {
      if (infoPtr != ffi.nullptr) {
        kernel32.heapFree(heap, 0, infoPtr);
      }
    }
  }

  @override
  Future<ProcessTerminationResult> terminateAndWait(
    Process process, {
    Duration exitTimeout = const Duration(seconds: 3),
  }) async {
    bool killedViaJob = false;
    bool killedViaTaskkill = false;
    bool killedDirect = false;

    if (_jobHandle != 0 && Platform.isWindows) {
      final kernel32 = _Kernel32Bindings.instance;
      if (kernel32 != null) {
        try {
          killedViaJob = kernel32.terminateJobObject(_jobHandle, 1) != 0;
        } catch (_) {}
        try {
          kernel32.closeHandle(_jobHandle);
        } catch (_) {}
      }
      _jobHandle = 0;
    }

    if (Platform.isWindows && (!killedViaJob || _taskkillRunner != null)) {
      try {
        final runner = _taskkillRunner ?? Process.run;
        final res = await runner(
          'taskkill',
          ['/PID', '${process.pid}', '/T', '/F'],
        ).timeout(const Duration(seconds: 2));
        killedViaTaskkill = res.exitCode == 0;
      } catch (_) {}
    }

    try {
      killedDirect = process.kill(ProcessSignal.sigkill);
    } catch (_) {
      try {
        killedDirect = process.kill();
      } catch (_) {}
    }

    int? code;
    try {
      code = await process.exitCode.timeout(
        exitTimeout,
        onTimeout: () => -1,
      );
    } catch (_) {
      code = -1;
    }

    return ProcessTerminationResult(
      terminatedViaJobObject: killedViaJob,
      terminatedViaTaskkill: killedViaTaskkill,
      terminatedViaDirectKill: killedDirect,
      exitCode: code,
    );
  }
}

typedef _CreateJobObjectWNative = ffi.IntPtr Function(
  ffi.Pointer<ffi.Void> lpJobAttributes,
  ffi.Pointer<ffi.Void> lpName,
);
typedef _CreateJobObjectWDart = int Function(
  ffi.Pointer<ffi.Void> lpJobAttributes,
  ffi.Pointer<ffi.Void> lpName,
);

typedef _SetInformationJobObjectNative = ffi.Int32 Function(
  ffi.IntPtr hJob,
  ffi.Uint32 jobObjectInformationClass,
  ffi.Pointer<ffi.Void> lpJobObjectInformation,
  ffi.Uint32 cbJobObjectInformationLength,
);
typedef _SetInformationJobObjectDart = int Function(
  int hJob,
  int jobObjectInformationClass,
  ffi.Pointer<ffi.Void> lpJobObjectInformation,
  int cbJobObjectInformationLength,
);

typedef _OpenProcessNative = ffi.IntPtr Function(
  ffi.Uint32 dwDesiredAccess,
  ffi.Int32 bInheritHandle,
  ffi.Uint32 dwProcessId,
);
typedef _OpenProcessDart = int Function(
  int dwDesiredAccess,
  int bInheritHandle,
  int dwProcessId,
);

typedef _AssignProcessToJobObjectNative = ffi.Int32 Function(
  ffi.IntPtr hJob,
  ffi.IntPtr hProcess,
);
typedef _AssignProcessToJobObjectDart = int Function(
  int hJob,
  int hProcess,
);

typedef _TerminateJobObjectNative = ffi.Int32 Function(
  ffi.IntPtr hJob,
  ffi.Uint32 uExitCode,
);
typedef _TerminateJobObjectDart = int Function(
  int hJob,
  int uExitCode,
);

typedef _CloseHandleNative = ffi.Int32 Function(ffi.IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

typedef _GetProcessHeapNative = ffi.IntPtr Function();
typedef _GetProcessHeapDart = int Function();

typedef _HeapAllocNative = ffi.Pointer<ffi.Void> Function(
  ffi.IntPtr hHeap,
  ffi.Uint32 dwFlags,
  ffi.Size dwBytes,
);
typedef _HeapAllocDart = ffi.Pointer<ffi.Void> Function(
  int hHeap,
  int dwFlags,
  int dwBytes,
);

typedef _HeapFreeNative = ffi.Int32 Function(
  ffi.IntPtr hHeap,
  ffi.Uint32 dwFlags,
  ffi.Pointer<ffi.Void> lpMem,
);
typedef _HeapFreeDart = int Function(
  int hHeap,
  int dwFlags,
  ffi.Pointer<ffi.Void> lpMem,
);

class _Kernel32Bindings {
  static _Kernel32Bindings? _cached;

  static _Kernel32Bindings? get instance {
    if (!Platform.isWindows) return null;
    if (_cached != null) return _cached;
    try {
      _cached = _Kernel32Bindings._(ffi.DynamicLibrary.open('kernel32.dll'));
      return _cached;
    } catch (_) {
      return null;
    }
  }

  final _CreateJobObjectWDart createJobObjectW;
  final _SetInformationJobObjectDart setInformationJobObject;
  final _OpenProcessDart openProcess;
  final _AssignProcessToJobObjectDart assignProcessToJobObject;
  final _TerminateJobObjectDart terminateJobObject;
  final _CloseHandleDart closeHandle;
  final _GetProcessHeapDart getProcessHeap;
  final _HeapAllocDart heapAlloc;
  final _HeapFreeDart heapFree;

  _Kernel32Bindings._(ffi.DynamicLibrary lib)
      : createJobObjectW = lib
            .lookupFunction<_CreateJobObjectWNative, _CreateJobObjectWDart>(
          'CreateJobObjectW',
        ),
        setInformationJobObject = lib.lookupFunction<
            _SetInformationJobObjectNative, _SetInformationJobObjectDart>(
          'SetInformationJobObject',
        ),
        openProcess =
            lib.lookupFunction<_OpenProcessNative, _OpenProcessDart>(
          'OpenProcess',
        ),
        assignProcessToJobObject = lib.lookupFunction<
            _AssignProcessToJobObjectNative, _AssignProcessToJobObjectDart>(
          'AssignProcessToJobObject',
        ),
        terminateJobObject = lib.lookupFunction<_TerminateJobObjectNative,
            _TerminateJobObjectDart>(
          'TerminateJobObject',
        ),
        closeHandle =
            lib.lookupFunction<_CloseHandleNative, _CloseHandleDart>(
          'CloseHandle',
        ),
        getProcessHeap =
            lib.lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>(
          'GetProcessHeap',
        ),
        heapAlloc = lib.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
          'HeapAlloc',
        ),
        heapFree = lib.lookupFunction<_HeapFreeNative, _HeapFreeDart>(
          'HeapFree',
        );
}
