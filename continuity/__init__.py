"""Soliton Session Continuity Layer — Step 1 Hot-Swap Engine MVP (stdlib only)."""

from .comparator import A3Comparator, A3Decision, CarrierMetrics
from .engine import (
    CarrierFaultController,
    ContinuityReceiver,
    ContinuitySender,
    HandoverRecord,
    TCPCarrierListener,
)
from .protocol import Frame, FrameType, ProtocolError, read_frame, write_frame
from .ring import ReplayBufferFull, ReplayRing, StreamReassembler

__all__ = [
    "A3Comparator",
    "A3Decision",
    "CarrierFaultController",
    "CarrierMetrics",
    "ContinuityReceiver",
    "ContinuitySender",
    "Frame",
    "FrameType",
    "HandoverRecord",
    "ProtocolError",
    "ReplayBufferFull",
    "ReplayRing",
    "StreamReassembler",
    "TCPCarrierListener",
    "read_frame",
    "write_frame",
]
