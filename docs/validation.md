# Transfer protocol and test results

**English** | [简体中文](validation.zh-CN.md) · [Back to README](../README.md)

## Connection lifecycle

The channel listens on a dynamic TCP port on the selected LAN IPv4 interface and advertises `_filetrans._tcp.local.`. Closing the channel stops the listener, discovery, queued tasks, and active sessions. Each time the channel opens, FileTrans generates a new TLS certificate. The transfer core runs on its own Tokio runtime. Flutter polls active tasks every 250 ms and estimates speed from roughly one second of progress.

The protocol identifier is `FileTrans/1`. Each frame starts with a four-byte big-endian length. Control messages use JSON and chunk payloads use raw bytes. The receiver enforces a length limit for each message type before reading the payload. Incompatible messages require a new protocol identifier.

1. The connecting peer sends the protocol identifier. The listener returns a temporary certificate. The client establishes TLS 1.3 and checks the presented certificate against that certificate. At this stage, neither the device name nor the certificate establishes the peer's identity.
2. Once the receiver enters the passcode, the peers exchange messages using the A and B roles in spake2 0.4. Both use the TLS exporter when deriving directional confirmation keys and verify each other's confirmation values. Failed authentication ends the request. Five failures from the same source in one minute trigger a temporary block. The receiver has 120 seconds to enter the passcode and 600 seconds after receiving a valid manifest to confirm or change the destination.
3. The sender submits a manifest with filenames, sizes, chunk information, and full-file BLAKE3 digests. The receiver allocates temporary storage only after the user reviews and accepts the manifest. Chunks are 4 MiB each, except for a potentially shorter final chunk. Resuming a transfer revalidates existing bytes.
4. The server sends a random session token and missing chunk indices over the authenticated control connection. Since 0.2.1, the `Ready` message can advertise `inline` mode. Android receivers use it for all transfers. Linux and Windows receivers use it when at most 32 MiB remains to transfer.
   - In inline mode, the sender writes marker `4`, the chunk index, and the data on the control connection, then waits for write acknowledgment `1`. After sending all chunks, it sends `2` and expects save confirmation `3`. A write or publication failure can return `0`. Detailed errors stay local.
   - Older peers and larger desktop transfers use separate data connections bound to the sender's address, certificate, and token. Each connection sends a file index, chunk index, and data, then waits for a write acknowledgment before continuing.
   - The engine allows two active transfers with up to eight data connections each. They share 16 chunk buffer permits. Manifest and system buffers are accounted for separately.
5. After all chunks arrive, the receiver verifies the complete files and syncs their contents. It then renames the local output, publishes documents in the authorized folder, or clears the download's pending flag before sending final confirmation. If that confirmation is lost, check the receiver's history and destination before resending to avoid duplicates.

The protocol uses [Rust spake2](https://docs.rs/spake2/0.4.0/spake2/) and the [TLS exporter](https://www.rfc-editor.org/rfc/rfc9266.html). The application handshake still needs independent review. The project makes no claim of wire compatibility with RFC 9382. The task database stores local paths, addresses, and progress. It omits passcodes and session tokens. FileTrans relies on device storage and directory permissions to protect files and temporary data at rest. It adds no application-level encryption at rest.

## System picker and connection recovery

Two peers running 0.2.2 negotiate `filetrans/1-picker` using TLS ALPN. This feature applies only after authentication and manifest delivery, while the receiver is still deciding whether to accept. When the user chooses a folder, the phone sends marker `5` and a random temporary credential on the existing connection. It waits for reply `1` from the computer before opening the system picker.

If the connection survives, the peers reuse it. If it resets, the computer verifies the original certificate and sends `Resume`. The phone checks the credential and original IP address to attach the connection to the same pending request.

After the user confirms, the phone sends `6` and waits for the computer to reply with `1` before preparing storage. The credential exists only in memory. It expires when confirmation ends, the user rejects or pauses the request, the request times out, or the channel closes. Once data transfer has started, resuming after an interruption still requires a new passcode. Peers that do not negotiate this feature use the original flow.

## Validation checklist

[GitHub Actions for commit `00e211d`](https://github.com/LazyCharles07/FileTrans/actions/runs/52884732184) passed all four jobs for the core, Linux DEB, Android APK, and Windows bundle. The Rust suite passed 22 tests on Linux and 24 on Windows. The checklist also records earlier local tests. Items without measurements remain pending.

| Area | What to verify | Results |
| --- | --- | --- |
| Rust unit and loopback tests | Path traversal, incorrect passcodes, mismatched TLS bindings, damaged chunks, recovery, cleanup, queues, interruption, and complete transfers | An earlier offline run of 0.2.2 with Rust 1.101.0 passed 19 tests. Two TCP tests encountered `EPERM` during socket creation. Both had passed in 0.1.0 and passed again in CI. |
| Flutter tests | Models, navigation, sorting, search, selection review, drag-and-drop passcode prompt, and layouts at 360, 800, 960, and 1280 logical pixels | An offline 0.2.2 run with `flutter_tester` passed 6 model and 8 UI tests. Phone layouts covered opening files from history, folder authorization, and storage management with mocked platform channels. |
| Linux build | Bridge generation, analysis, Flutter release build, Rust shared library, and bundle startup | The Linux x86_64 release build passed. The extracted tar.gz and DEB contents matched. Both passed Dart-to-Rust calls and temporary database initialization. A user confirmed launching the release directory directly. A screenshot showed the three-pane home screen, file list, and closed channel. Startup and interaction after DEB installation remain pending. |
| Android build | APK signature, integrity, architectures, JNI, and Flutter bridge symbols | The 0.2.2 test APK targets API 36 with a minimum of API 29 and supports arm64-v8a and x86_64. Signature verification, comparison with the previous certificate, ZIP integrity, and 16 KiB alignment passed for the local build. An in-place update on a device remains pending. |
| Device combinations | Two Linux computers, phone ↔ computer, tablet ↔ phone, automatic discovery, and manual addresses | Pending |
| User consent | Hide filenames before authentication, leave the destination untouched on rejection or timeout, and stop listening when closed | Pending |
| Interruptions | Close the channel, disconnect the network, kill the process, and restart. After reauthentication, replace only missing or damaged chunks. | Pending |
| File sets | Chinese names, empty directories, zero-byte files, deep paths, duplicate names, and 10,000 small files | Pending |
| Storage | Direct writes, resuming, name conflicts, caches, permissions, and low space | Rust file descriptor simulations, Kotlin name conflict tests, and JNI round trips across threads on a desktop JVM passed. Document providers, MediaStore, and storage usage need [physical device testing](android-storage.md). |
| Android background transfers | Foreground services on Android 10–13, user-initiated transfer jobs on 14 or later, screen lock, and pausing from notifications | Pending |
| Performance | Single files of 100 MB, 1 GB, 10 GB, and 50 GB in both directions over the same path | Pending |
| Security review | Independent review of session authentication, data connection authorization, resource limits, and local path handling | Pending review |

Use iperf3 on the same network, devices, and transfer direction as the baseline. Record scanning, chunk transfer, receiver verification, total elapsed time, peak memory, and CPU usage separately. When storage and CPU are not bottlenecks, the target is 85% of baseline throughput during the chunk transfer phase. Report end-to-end results separately. Use an independent digest tool to compare inputs and outputs.

For Android device testing, see [user-initiated data transfer jobs](https://developer.android.com/develop/background-work/background-tasks/uidt) and the [system document picker](https://developer.android.com/training/data-storage/shared/documents-files). If Android stops a job, reopen the app and resume with a new passcode.

## Local offline build of 0.2.2

The original offline environment blocked network sockets, preventing the Gradle daemon from establishing a local connection. For that APK, `flutter assemble` from Flutter 3.35.7 produced AOT code for both architectures. The build used cargo-ndk, Kotlin 2.1, D8, AAPT2, zipalign, and apksigner to compile, package, and sign offline. It reused dependencies, the merged manifest, and resources from the previous Gradle build. The package name and permissions stayed unchanged. The build used version code 4 and the same local test certificate. It was never run on a phone. Regular builds use `scripts/build.sh android`. Keep the same test key for in-place updates.

The core document tests use local file descriptors to simulate reads and writes. They cover per-chunk verification, directory sorting, empty folders, source modifications, older history records, cache cleanup, and resuming with only the last 17 bytes missing. Document permissions, filesystems, and network behavior still need testing on a phone.

## Transfer regression tests for 0.2.2

- In-memory TLS tests cut the original stream and force the first reconnection attempt to fail with a connection refusal. They verify the original request and final files when confirmation happens either after reconnection or during recovery. Other cases cover the wrong source address, invalidated credentials after stopping, and older peers without ALPN negotiation. Switching to the system picker and real network behavior still need device tests.
- Each peer uses a monotonic clock to time the interval from entering the transfer phase to the start of verification. Only successfully transferred bytes in the current session count. Older records without timing data omit average speed. Transfers under 100 ms show only elapsed time and bytes transferred.
- In-memory TLS tests use real passcode authentication, SQLite, and file I/O. Local file descriptors simulate Android document services. Cases include choosing another folder on the same request when authorization expires, reporting first-chunk write failures to both peers, resuming a single download after restart, and handling older `Ready` messages. The 8,388,677-byte sample at `dist/互传测试/样本` checks file contents, Chinese paths, zero-byte files, and empty folders.
- The queue test fills both transfer slots and simulates the receiver releasing one after preparation fails. Before the fix, the queued sender timed out. It now acquires the slot.
- Phone-sized Flutter tests simulate picker errors, pressing Back, expired permissions, reopening the dialog after preparation fails, and switching to in-app storage. Changing the destination still requires explicit confirmation.
- When an Android background notification job stops, monitoring ends. Scheduler changes while the app is visible leave foreground transfers running. An explicit user stop still pauses them. See [JobService](https://developer.android.com/reference/android/app/job/JobService#onStopJob(android.app.job.JobParameters)) and [JobParameters](https://developer.android.com/reference/android/app/job/JobParameters#STOP_REASON_USER).

The following command generates a sample with the same structure. To reuse an existing sample, set `FILETRANS_SAMPLE="$PWD/dist/互传测试/样本"` before running the command.

```bash
cargo test --manifest-path core/Cargo.toml network::tests
```
