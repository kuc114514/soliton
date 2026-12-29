"""Binary frame protocol for the Soliton Session Continuity Layer MVP.

Fixed 24-byte big-endian header (directly portable to Go encoding/binary):
    - version     (uint8)  : protocol version (currently 1)
    - frame_type  (uint8)  : FrameType enum (DATA, ACK, HANDOVER, HANDOVER_ACK, FIN)
    - flags       (uint16) : reserved / bitflags
    - stream_id   (uint32) : logical stream identifier
    - epoch       (uint32) : monotonically increasing handover epoch for fencing
    - offset      (uint64) : byte offset in the logical stream (DATA start / ACK cum)
    - payload_len (uint32) : byte length of following payload
"""

from __future__ import annotations

import socket
import struct
from dataclasses import dataclass
from enum import IntEnum

PROTOCOL_VERSION = 1
HEADER_STRUCT = struct.Struct("!BBHIIQI")
HEADER_SIZE = HEADER_STRUCT.size  # 24 bytes
MAX_PAYLOAD_SIZE = 1024 * 1024  # 1 MiB hard cap per frame


class FrameType(IntEnum):
    DATA = 1
    ACK = 2
    HANDOVER = 3
    HANDOVER_ACK = 4
    FIN = 5


class ProtocolError(Exception):
    """Raised when a malformed or unsupported frame is encountered."""


@dataclass(frozen=True, slots=True)
class Frame:
    frame_type: FrameType
    stream_id: int
    epoch: int
    offset: int
    payload: bytes = b""
    flags: int = 0
    version: int = PROTOCOL_VERSION

    def encode(self) -> bytes:
        if len(self.payload) > MAX_PAYLOAD_SIZE:
            raise ProtocolError(
                f"payload too large: {len(self.payload)} > {MAX_PAYLOAD_SIZE}"
            )
        header = HEADER_STRUCT.pack(
            self.version,
            int(self.frame_type),
            self.flags,
            self.stream_id,
            self.epoch,
            self.offset,
            len(self.payload),
        )
        return header + self.payload

    @classmethod
    def decode_header(cls, header_bytes: bytes) -> tuple[int, FrameType, int, int, int, int, int]:
        if len(header_bytes) != HEADER_SIZE:
            raise ProtocolError(
                f"invalid header length: expected {HEADER_SIZE}, got {len(header_bytes)}"
            )
        ver, ftype_raw, flags, stream_id, epoch, offset, payload_len = (
            HEADER_STRUCT.unpack(header_bytes)
        )
        if ver != PROTOCOL_VERSION:
            raise ProtocolError(f"unsupported protocol version: {ver}")
        try:
            ftype = FrameType(ftype_raw)
        except ValueError as exc:
            raise ProtocolError(f"unknown frame type: {ftype_raw}") from exc
        if payload_len > MAX_PAYLOAD_SIZE:
            raise ProtocolError(
                f"payload_len exceeds maximum: {payload_len} > {MAX_PAYLOAD_SIZE}"
            )
        return ver, ftype, flags, stream_id, epoch, offset, payload_len

    @classmethod
    def decode(cls, raw: bytes) -> Frame:
        if len(raw) < HEADER_SIZE:
            raise ProtocolError("buffer shorter than frame header")
        ver, ftype, flags, stream_id, epoch, offset, payload_len = cls.decode_header(
            raw[:HEADER_SIZE]
        )
        if len(raw) < HEADER_SIZE + payload_len:
            raise ProtocolError(
                f"truncated payload: expected {payload_len}, got {len(raw) - HEADER_SIZE}"
            )
        payload = raw[HEADER_SIZE : HEADER_SIZE + payload_len]
        return cls(
            frame_type=ftype,
            stream_id=stream_id,
            epoch=epoch,
            offset=offset,
            payload=payload,
            flags=flags,
            version=ver,
        )


def _recv_exact(sock: socket.socket, n: int) -> bytes | None:
    """Read exactly n bytes from sock. Returns None on clean EOF before first byte."""
    if n == 0:
        return b""
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            if not buf:
                return None
            raise EOFError(f"unexpected EOF after {len(buf)}/{n} bytes")
        buf.extend(chunk)
    return bytes(buf)


def read_frame(sock: socket.socket) -> Frame | None:
    """Read one framed message from a TCP socket. Returns None on clean EOF."""
    header = _recv_exact(sock, HEADER_SIZE)
    if header is None:
        return None
    ver, ftype, flags, stream_id, epoch, offset, payload_len = Frame.decode_header(
        header
    )
    payload = _recv_exact(sock, payload_len)
    if payload is None:
        raise EOFError(f"unexpected EOF while reading {payload_len}-byte payload")
    return Frame(
        frame_type=ftype,
        stream_id=stream_id,
        epoch=epoch,
        offset=offset,
        payload=payload,
        flags=flags,
        version=ver,
    )


def write_frame(sock: socket.socket, frame: Frame) -> None:
    """Serialize and write a frame completely to a TCP socket."""
    sock.sendall(frame.encode())
