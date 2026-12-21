#!/usr/bin/env python3
import argparse
import hashlib
import random
from pathlib import Path

BLOCK_SIZE = 64 * 1024
PIECE_LENGTH = 256 * 1024
MP4_SIZE = 276_134_947
POSTER_SIZE = 310_380
SRT_SIZE = 140

rng = random.Random(1234)
BLOCK = bytes(rng.randrange(0, 256) for _ in range(BLOCK_SIZE))


def first_block(prefix):
    return prefix + BLOCK[len(prefix):]


MP4_PREFIX = bytes.fromhex("000000206674797069736f6d0000020069736f6d69736f32617663316d703431")
FIRST_BLOCKS = {
    "Big Buck Bunny.en.srt": first_block(b"SwiftLoad local WebTorrent fixture subtitle\n"),
    "Big Buck Bunny.mp4": first_block(MP4_PREFIX),
    "poster.jpg": first_block(b"SwiftLoad local WebTorrent fixture poster\n"),
}

FILES = [
    ("Big Buck Bunny.en.srt", SRT_SIZE),
    ("Big Buck Bunny.mp4", MP4_SIZE),
    ("poster.jpg", POSTER_SIZE),
]


def pattern_slice(name, start, end):
    first = FIRST_BLOCKS[name]
    output = []
    position = start
    while position <= end:
        source = first if position < BLOCK_SIZE else BLOCK
        offset = position if position < BLOCK_SIZE else position % BLOCK_SIZE
        count = min(end - position + 1, BLOCK_SIZE - offset)
        output.append(source[offset:offset + count])
        position += count
    return b"".join(output)


def bencode(value):
    if isinstance(value, int):
        return b"i" + str(value).encode() + b"e"
    if isinstance(value, str):
        value = value.encode()
    if isinstance(value, bytes):
        return str(len(value)).encode() + b":" + value
    if isinstance(value, list):
        return b"l" + b"".join(bencode(item) for item in value) + b"e"
    if isinstance(value, dict):
        encoded = []
        for key in sorted(value):
            encoded.append(bencode(key) + bencode(value[key]))
        return b"d" + b"".join(encoded) + b"e"
    raise TypeError(type(value))


def pieces():
    result = []
    pending = bytearray()
    for name, size in FILES:
        position = 0
        while position < size:
            end = min(position + BLOCK_SIZE, size) - 1
            pending.extend(pattern_slice(name, position, end))
            position = end + 1
            while len(pending) >= PIECE_LENGTH:
                piece = bytes(pending[:PIECE_LENGTH])
                del pending[:PIECE_LENGTH]
                result.append(hashlib.sha1(piece).digest())
    if pending:
        result.append(hashlib.sha1(bytes(pending)).digest())
    return b"".join(result)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("output_dir")
    parser.add_argument("webseed_base_url")
    args = parser.parse_args()

    output = Path(args.output_dir)
    output.mkdir(parents=True, exist_ok=True)
    base_url = args.webseed_base_url.rstrip("/") + "/"
    info = {
        b"name": b"Big Buck Bunny",
        b"piece length": PIECE_LENGTH,
        b"pieces": pieces(),
        b"files": [
            {b"length": size, b"path": [name.encode()]}
            for name, size in FILES
        ],
    }
    torrent = {
        b"created by": b"SwiftLoad tests",
        b"encoding": b"UTF-8",
        b"info": info,
        b"url-list": [base_url.encode()],
    }
    target = output / "big-buck-bunny-local.torrent"
    target.write_bytes(bencode(torrent))
    print(target)


if __name__ == "__main__":
    main()
