---
name: leaked-test-container-diagnosis
description: How to find what keeps a finished test's container alive when the .container trait reports that it outlived its test
type: reference
---

# Finding what holds a leaked test container

The `.container` trait fails a test whose container stays alive after the test
ends. To find what holds it:

- Pause the test host once the leak is recorded: temporarily sleep a few
  minutes after the trait's `Issue.record`, run the suite, and read the host's
  pid from a `PodHaven[<pid>` log line.
- `heap <pid> -addresses Container` lists each live `Container` (32 bytes).
  The one that `TaskLocal<Container>.defaultValue` references is the global
  default.
- `leaks <pid> --traceTree=<address>` prints what references one. Read only
  its first few levels: a `Task stack` with a `[capture]` is a task whose
  task-local binding holds the container, and the levels under it name what
  the task waits on, such as an `AsyncStream._Storage` or a GRDB
  `TaskValueObservationScheduler`. Deeper `Swift Metadata` and `Region` roots
  are noise from the conservative scan.
- `lldb -b -p <pid> -o "language swift task backtrace <address>"` names the
  functions that task waits in, Apple's included. Its address is that of the
  second `Task stack` in the tree, under the one with the `[capture]`.

The holders found then (jubishop/podhaven#1186) were loops that never end on
their own, in services and view utilities; finite work stuck on a fake, such as
a pending `FakeSleeper` sleep or a held `FakeDataFetchable` response; a screen
the test never made disappear; a presented sheet whose `PlayBarViewModel`
stores its container; and a registration closure that captured its container
strongly. Dropping every `AsyncStream.Continuation` doesn't finish the stream,
so its consumer waits until it is cancelled.

jubishop/podhaven#1243 found another: a test helper standing in for SwiftUI's
`.task` cancelled its unstructured task one hop after calling `disappear()`,
so a value arriving in between restarted work that nothing cancelled again.
To reproduce such a race in a diagnostic experiment, write from a task off
the main actor, then block the main actor with `usleep` before the teardown,
which queues the value ahead of the cancellation.

jubishop/podhaven#1402 found one of Apple's: on a Simulator, the first text
selection that UIKit lays out in a process, such as when a window with an
edited text field hides, asks once whether enhanced Siri is available, and
WritingTools starts a task to watch that for as long as the process runs. It
kept the container of whichever test came first, so the trait now lays out a
selection before any test has a container. Any system task that starts on first
use can do the same, and then only the first test to use it fails, never its
repetitions.

To find what starts such a task, attach `lldb` to the test host before its
first test, break on `swift_task_create` with a Python callback that keeps only
backtraces whose nearest frames are in the framework, and read the first one.
Narrowing it down by trying one view operation after another missed it twice.
