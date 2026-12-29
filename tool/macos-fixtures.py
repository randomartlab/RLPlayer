#!/usr/bin/env python3
"""Create synthetic audio/video for native macOS integration tests."""
import argparse
import concurrent.futures
import pathlib
import shutil
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--ffmpeg', default=shutil.which('ffmpeg'))
parser.add_argument('--output', default='/tmp/rlplayer-codecs')
args = parser.parse_args()
if not args.ffmpeg:
    parser.error('Pass --ffmpeg or put ffmpeg on PATH')
root = pathlib.Path(args.output)
root.mkdir(parents=True, exist_ok=True)


def create(item):
    extension, codec = item
    command = [args.ffmpeg, '-hide_banner', '-loglevel', 'error', '-y']
    if extension in ('mp4', 'mkv', 'webm'):
        command += ['-f', 'lavfi', '-i', 'color=c=blue:s=320x180:d=4',
                    '-f', 'lavfi', '-i', 'sine=frequency=440:duration=4',
                    '-c:v', codec, '-pix_fmt', 'yuv420p', '-c:a',
                    'libopus' if extension == 'webm' else 'aac', '-shortest']
    else:
        command += ['-f', 'lavfi', '-i', 'sine=frequency=440:duration=4',
                    '-ac', '2', '-c:a', codec]
    subprocess.run(command + [str(root / f'sample.{extension}')], check=True)
    print(f'Created sample.{extension}')


formats = {'wav': 'pcm_s16le', 'mp3': 'libmp3lame', 'flac': 'flac',
           'ogg': 'libvorbis', 'opus': 'libopus', 'wma': 'wmav2',
           'mp4': 'libx264', 'mkv': 'libx264', 'webm': 'libvpx-vp9'}
with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
    list(pool.map(create, formats.items()))
