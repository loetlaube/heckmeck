#!/usr/bin/env python3
"""Extract Mini2Plus V2 frame payloads from a Wireshark USBPcap recording."""

import argparse
import gzip
from pathlib import Path
from shutil import copyfileobj
from struct import Struct, unpack_from
from tempfile import TemporaryFile


FRAME_BYTES = 176_128
USBPCAP_LINK_TYPE = 249
USBPCAP_HEADER = Struct("<HQIHBHHBBI")
CAMERA_ID = b"\xdf\x2b\x02\x01"


def usb_packets(source):
    interfaces = []
    section = 0
    while header := source.read(8):
        if len(header) != 8:
            raise ValueError("Incomplete PCAPNG block header")
        kind, length = unpack_from("<II", header)
        if section == 0 and kind != 0x0A0D0D0A:
            raise ValueError("Expected a Wireshark PCAPNG capture")
        if length < 12 or length % 4:
            raise ValueError("Invalid PCAPNG block length")
        block = source.read(length - 8)
        if len(block) != length - 8:
            raise ValueError("Incomplete PCAPNG block")
        if unpack_from("<I", block, len(block) - 4)[0] != length:
            raise ValueError("PCAPNG block lengths disagree")
        if kind == 0x0A0D0D0A:
            if length < 28 or block[:4] != b"\x4d\x3c\x2b\x1a":
                raise ValueError("Expected a little-endian Wireshark PCAPNG capture")
            section += 1
            interfaces.clear()
        elif kind == 1 and length >= 20:
            interfaces.append(unpack_from("<H", block)[0])
        elif kind == 6 and length >= 32:
            interface, _, _, captured, original = unpack_from("<IIIII", block)
            if interface >= len(interfaces) or 20 + captured > len(block) - 4:
                raise ValueError("Invalid PCAPNG enhanced packet")
            if interfaces[interface] == USBPCAP_LINK_TYPE:
                yield (section, interface), block[20:20 + captured], captured == original


class BulkFrames:
    def __init__(self):
        self.fid = None
        self.frame = bytearray()
        self.discard = False

    def push(self, payload, complete):
        if len(payload) < 2:
            self.discard = True
            return None
        header_size, flags = payload[:2]
        fid = flags & 1
        if fid != self.fid:
            self.frame.clear()
            self.discard = False
            self.fid = fid
        if not complete or flags & 0x40 or not 2 <= header_size <= len(payload):
            self.discard = True
        if not self.discard:
            self.frame.extend(payload[header_size:])
            self.discard = len(self.frame) > FRAME_BYTES
        if not flags & 2 or self.discard:
            return None
        self.discard = True
        if (len(self.frame) == FRAME_BYTES
                and self.frame[0x18200:0x18204] == b"\xdd\xcc\xbb\xaa"
                and self.frame[0x2a800:0x2a804] == b"\xff\xff\xee\xee"):
            return bytes(self.frame)
        return None


def recordings(source):
    streams = {}
    for location, packet, complete in usb_packets(source):
        if len(packet) < USBPCAP_HEADER.size:
            continue
        header, _, status, _, info, bus, device, endpoint, transfer, size = USBPCAP_HEADER.unpack_from(packet)
        if not USBPCAP_HEADER.size <= header <= len(packet) or not info & 1:
            continue
        key = (*location, bus, device)
        payload = packet[header:]
        if (transfer == 2 and header > USBPCAP_HEADER.size and packet[USBPCAP_HEADER.size] == 3
                and status == 0 and payload[:2] == b"\x12\x01" and len(payload) == 18):
            if payload[8:12] == CAMERA_ID:
                streams[key] = BulkFrames()
            else:
                streams.pop(key, None)
        if endpoint == 0x81 and transfer == 3 and size and key in streams:
            frame = streams[key].push(payload, complete and status == 0 and len(payload) == size)
            if frame is not None:
                yield frame


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path, help="input .pcapng or .pcapng.gz")
    parser.add_argument("output", type=Path, help="new .raw output file")
    args = parser.parse_args()
    opener = gzip.open if args.capture.suffix == ".gz" else open
    try:
        with opener(args.capture, "rb") as source, TemporaryFile() as staging:
            frame_count = 0
            for frame in recordings(source):
                staging.write(frame)
                frame_count += 1
            if not frame_count:
                raise ValueError("No complete matching frames. Capture the camera's USB device descriptor and active video stream.")
            staging.seek(0)
            with args.output.open("xb") as output:
                copyfileobj(staging, output)
    except (OSError, EOFError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    print(f"Wrote {frame_count} frames to {args.output}")


if __name__ == "__main__":
    main()
