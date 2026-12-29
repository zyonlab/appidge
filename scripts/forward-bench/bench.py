"""转发测试台:先查各种坏代理下的行为(不通过则退出码 1),再测吞吐、延迟、CPU。只用本机回环。"""
import socket, subprocess, sys, threading, time

BASE = 19390            # +1 没人监听  +2 接了不应答  +3 说连不到目标  +4 正常  +5 每次回话慢 50 毫秒  +6 同上,闲 0.1 秒就断
SOURCE, RELAY, UDP = 19500, 19501, 19502
closed_by_client = []


def listen(port, handle):
    server = socket.socket()
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(('127.0.0.1', port))
    server.listen(512)
    while True:
        connection, _ = server.accept()
        threading.Thread(target=guarded, args=(handle, connection), daemon=True).start()


def guarded(handle, connection):
    try:
        handle(connection)
    except OSError:
        pass
    finally:
        connection.close()


def silent(connection):
    while connection.recv(64):
        pass


def socks(reply):
    def handle(connection):
        connection.recv(16)
        connection.sendall(b'\x05\x00')
        connection.recv(300)
        connection.sendall(bytes([5, reply, 0, 1]) + b'\0' * 6)
        connection.settimeout(3)
        if reply and connection.recv(1) == b'':
            closed_by_client.append(1)
    return handle


def distant(idle):
    """像在远处的代理:问好、连目标各要等 50 毫秒。"""
    def handle(connection):
        connection.recv(16)
        time.sleep(0.05)
        connection.sendall(b'\x05\x00')
        connection.settimeout(idle)
        if connection.recv(300):
            time.sleep(0.05)
            connection.sendall(bytes([5, 0, 0, 1]) + b'\0' * 6)
    return handle


def source(connection):
    """D<8 位字节数> 下发数据;E 开头回 1 字节;H 开头:等对方说完(半关闭),过 0.3 秒再回复。"""
    connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    block = b'\0' * (1 << 20)
    while head := connection.recv(9):
        if head[:1] == b'E':
            connection.sendall(b'x')
        elif head[:1] == b'H':
            while connection.recv(64):
                pass
            time.sleep(0.3)
            connection.sendall(b'late reply')
            return
        else:
            left = int(head[1:])
            while left > 0:
                connection.sendall(block[:min(left, len(block))])
                left -= len(block)


def connect(port):
    connection = socket.create_connection(('127.0.0.1', port), timeout=30)
    connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    return connection


def download(port, size):
    with connect(port) as connection:
        connection.sendall(b'D%08d' % size)
        while size:
            data = connection.recv(min(size, 1 << 20))
            if not data:
                raise EOFError('connection closed early')
            size -= len(data)


def process(pid, field):
    return subprocess.check_output(['ps', '-o', field + '=', '-p', str(pid)], text=True).strip()


def cpu_seconds(pid):
    total = 0.0
    for part in process(pid, 'time').split(':'):
        total = total * 60 + float(part)
    return total


def half_close():
    with connect(RELAY) as connection:
        connection.sendall(b'H' * 9)
        connection.shutdown(socket.SHUT_WR)
        reply = b''
        while data := connection.recv(64):
            reply += data
    passed = reply == b'late reply'
    print('ok  ' if passed else 'FAIL', 'reply after half-close →', reply)
    return passed


def measure(name, port, pid):
    parts = []
    for connections, size, repeats in ((1, 99_000_000, 6), (32, 64_000_000, 1)):
        cpu, start = cpu_seconds(pid) if pid else 0, time.time()
        for _ in range(repeats):
            threads = [threading.Thread(target=download, args=(port, size)) for _ in range(connections)]
            [thread.start() for thread in threads]
            [thread.join() for thread in threads]
        gigabytes = connections * size * repeats / 1e9
        text = f'{connections} conn {gigabytes * 8 / (time.time() - start):5.1f} Gbit/s'
        parts.append(text + (f' cpu {(cpu_seconds(pid) - cpu) / gigabytes:.2f} s/GB' if pid else ''))
    trips, dials = [], []
    with connect(port) as connection:
        for _ in range(2000):
            start = time.perf_counter()
            connection.sendall(b'E' * 9)
            connection.recv(1)
            trips.append((time.perf_counter() - start) * 1e6)
    for _ in range(500):
        start = time.perf_counter()
        with connect(port) as connection:
            connection.sendall(b'E' * 9)
            connection.recv(1)
        dials.append((time.perf_counter() - start) * 1e3)
    trips.sort()
    dials.sort()
    parts.append(f'rtt p50 {trips[1000]:.0f} p99 {trips[1980]:.0f} us')
    parts.append(f'new conn p50 {dials[250]:.2f} p99 {dials[495]:.2f} ms')
    if pid:
        parts.append(f'rss {int(process(pid, "rss")) / 1024:.0f} MB')
    print(f'{name:8}', ' | '.join(parts), flush=True)


def main():
    if sys.argv[1] == 'source':
        return listen(SOURCE, source)
    binary = sys.argv[1]
    for offset, handle in ((2, silent), (3, socks(5)), (4, socks(0)), (5, distant(20)), (6, distant(0.1))):
        threading.Thread(target=listen, args=(BASE + offset, handle), daemon=True).start()
    # 数据源放在另一个进程,不和测量争 Python 的锁。
    children = [subprocess.Popen([sys.executable, '-I', __file__, 'source']),
                subprocess.Popen([binary, 'relay', str(RELAY), str(SOURCE)])]
    try:
        time.sleep(1)
        passed = subprocess.run([binary, 'dial', str(BASE)]).returncode == 0
        time.sleep(0.2)
        released = len(closed_by_client) == 5
        print('ok  ' if released else 'FAIL', f'failed dials release their connection → {len(closed_by_client)}/5')
        passed = half_close() and released and passed
        passed = subprocess.run([binary, 'churn', str(SOURCE)]).returncode == 0 and passed
        passed = subprocess.run([binary, 'udp', str(UDP)]).returncode == 0 and passed
        if '--quick' not in sys.argv:
            for _ in range(3):
                measure('direct', SOURCE, None)
                measure('relay', RELAY, children[1].pid)
    finally:
        for child in children:
            child.kill()
    sys.exit(0 if passed else 1)


main()
