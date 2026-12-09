import Foundation
import Darwin
import ClarityAutomationProtocol

final class AutomationServer {
    private var listener: DispatchSourceRead?
    private var lockFD: Int32 = -1
    private let queue = DispatchQueue(label: "app.clarity.automation.accept")
    private let clients = DispatchQueue(label: "app.clarity.automation.clients", attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 8)
    private let lock = NSLock()
    private var active = Set<Int32>()
    private var stopped = false

    func start(handler: @escaping (ClarityCommand, @escaping (ClarityReply) -> Void) -> Void) throws {
        try AutomationSocket.prepareDirectory()
        let lockPath = AutomationSocket.directory + "/automation.lock"
        lockFD = Darwin.open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            if lockFD >= 0 { close(lockFD); lockFD = -1 }
            throw CommandError("Another Clarity automation server is already running")
        }
        do {
            let fd = try AutomationSocket.makeSocket()
            var bound = false
            do {
                // Only remove our own stale socket after obtaining the process lock.
                var info = stat()
                if lstat(AutomationSocket.path, &info) == 0 {
                    guard info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFSOCK else { throw CommandError("Unsafe existing automation socket") }
                    unlink(AutomationSocket.path)
                }
                var address = try AutomationSocket.address()
                let result = withUnsafePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
                }
                guard result == 0 else { throw AutomationSocket.systemError("bind") }
                bound = true
                guard chmod(AutomationSocket.path, 0o600) == 0, listen(fd, 8) == 0 else { throw AutomationSocket.systemError("listen") }
                guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw AutomationSocket.systemError("fcntl") }
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                source.setEventHandler { [weak self] in
                    guard let self else { return }
                    while true {
                        let client = accept(fd, nil, nil)
                        if client < 0 { break }
                        guard self.slots.wait(timeout: .now()) == .success else { close(client); continue }
                        self.lock.lock()
                        if self.stopped { self.lock.unlock(); close(client); self.slots.signal(); break }
                        self.active.insert(client); self.lock.unlock()
                        AutomationSocket.configure(client)
                        self.clients.async { [self] in
                            // The slot stays occupied until the app has replied (or times out).
                            let done = DispatchSemaphore(value: 0)
                            var reply: ClarityReply?
                            let replyLock = NSLock()
                            do {
                                try AutomationSocket.verifyPeer(client)
                                let command = try AutomationSocket.receive(ClarityCommand.self, from: client)
                                let deadline = DispatchTime.now() + 22
                                DispatchQueue.main.async { [weak self] in
                                    // A modal UI can delay main-queue work. Never execute
                                    // a queued write after its caller already timed out.
                                    guard let self, !self.isStopped, DispatchTime.now() < deadline else { done.signal(); return }
                                    handler(command) { value in replyLock.lock(); reply = value; replyLock.unlock(); done.signal() }
                                }
                                if done.wait(timeout: deadline) == .timedOut { throw CommandError("App command timed out") }
                                replyLock.lock(); let response = reply ?? ClarityReply(error: "App stopping"); replyLock.unlock()
                                try AutomationSocket.send(response, to: client)
                            } catch { try? AutomationSocket.send(ClarityReply(error: error.localizedDescription), to: client) }
                            self.lock.lock(); self.active.remove(client); close(client); self.lock.unlock(); self.slots.signal()
                        }
                    }
                }
                source.setCancelHandler { close(fd) }
                listener = source; source.resume()
            } catch { close(fd); if bound { unlink(AutomationSocket.path) }; throw error }
        } catch { close(lockFD); lockFD = -1; throw error }
    }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func stop() {
        lock.lock(); stopped = true; active.forEach { shutdown($0, SHUT_RDWR) }; lock.unlock()
        listener?.cancel(); listener = nil
        if lockFD >= 0 { unlink(AutomationSocket.path); close(lockFD); lockFD = -1 }
    }
    deinit { stop() }
}
