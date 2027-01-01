#!/usr/bin/env python3
"""Make an offline, interactive A/B viewer from two Compare runs, without resampling any PNG."""
import argparse
import base64
import csv
import json
from pathlib import Path

rates = (8500, 32000)
moments = (2, 6, 12)


def collect(directory, reference):
    output = {}
    for rate in rates:
        stem = f'{rate}-zoomMove'
        frames = directory / stem
        source = (frames / 'source.png').read_bytes()
        if reference and reference != source:
            raise ValueError(f'Source raster mismatch in {directory}/{stem}')
        reference = source
        with (directory / (stem + '.csv')).open(encoding='utf-8') as file:
            table = list(csv.DictReader(file))
        if not table or float(table[-1]['visible']) < 19:
            raise ValueError('Run ended before the last measurement')
        result = {}
        for sec in moments:
            at = [row for row in table if float(row['visible']) <= sec]
            if not at:
                raise ValueError(f'No screen by t={sec}')
            encoded = base64.b64encode((frames / f's{sec}.png').read_bytes()).decode('ascii')
            result[sec] = dict(src='data:image/png;base64,' + encoded,
                               score=float(at[-1]['full']),
                               kb=sum(int(row['base']) + int(row['extra']) for row in at) / 1000)
        output[rate] = result
    return output, reference


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('old', type=Path)
    parser.add_argument('new', type=Path)
    parser.add_argument('destination', type=Path)
    args = parser.parse_args()
    before, sample = collect(args.old, None)
    after, _ = collect(args.new, sample)
    template = Path(__file__).with_name('Comparison.html').read_text(encoding='utf-8')
    args.destination.write_text(template.replace('/*TEST_FRAMES*/null', json.dumps([before, after], separators=(',', ':'))),
                                encoding='utf-8')


if __name__ == '__main__':
    main()
