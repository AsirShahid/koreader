#!/usr/bin/env python3
"""A name server that loses the first question for each name (tools/crossplay/dns/retry_test.lua).

    lostdns.py PORT

UDP on 127.0.0.1:PORT. The first datagram about a name gets no answer, as on a link that dropped it. Every later one
is answered: 127.0.0.1 for an A question, no address for any other kind.
"""
import socket, struct, sys

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", int(sys.argv[1])))
seen = set()
print("READY", flush=True)
while True:
    data, peer = s.recvfrom(2048)
    if len(data) < 17:
        continue
    # The question: labels up to a zero byte, then its type and class.
    i = 12
    while i < len(data) and data[i] != 0:
        i += 1 + data[i]
    if i + 5 > len(data):
        continue
    name = data[12:i].lower()
    qtype = struct.unpack("!H", data[i + 1:i + 3])[0]
    question = data[12:i + 5]
    if name not in seen:
        seen.add(name)
        continue
    answer = b""
    if qtype == 1:
        answer = b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 60, 4) + bytes([127, 0, 0, 1])
    head = data[:2] + struct.pack("!HHHHH", 0x8180, 1, 1 if answer else 0, 0, 0)
    s.sendto(head + question + answer, peer)
