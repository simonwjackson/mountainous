"""Pure export contract. The disposable server test covers the real _inspect."""
from copy import deepcopy
from dataclasses import replace
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch
from uuid import uuid4


tool = runpy.run_path(str(Path(__file__).with_name('media-custody-display.py')))
ROOT = Path('/srv/range/media/tv')


class Display(unittest.TestCase):
    def setUp(self):
        title = tool['TITLE']
        pairs = tuple(tool['Pair'](n, uuid4().hex, uuid4().hex, str(ROOT / title / f'{n}.mp4'),
                                   str(ROOT / 'simon' / title / f'{n}.mp4'), str(n), f'Show {n}', 100, 100, str(n)*64)
                      for n in (4, 5, 6))
        series = uuid4().hex
        self.review = tool['Review']('server', uuid4().hex, series, series, uuid4().hex, '12', pairs)
        self.baseline = dict(Version=1, Server='server', Admin=self.review.admin, Series=series, Episodes=[
            dict(Old=str(uuid4()), New=str(uuid4()), Legacy=str(ROOT / title / f'old{n}.mp4'),
                 Replacement=str(ROOT / 'simon' / title / f'old{n}.mp4'), Season=1, Number=n, Bytes=10)
            for n in range(1, 174)])
        self.baseline['Episodes'][0]['Alternate'] = dict(Tvdb='991', Name='Other', Ticks=10, MissingScryerBinding=True)

    def export(self, *, reviewed='digest', history=()):
        approved = tool['export_digest'](reviewed, self.baseline)
        observed = ('digest', {}, [(1, n, 10) for n in range(3)], history)
        with patch.dict(tool['export'].__globals__, _inspect=lambda *_: observed):
            return tool['export'](None, None, None, self.review, self.baseline, approved)

    def test_preserve_and_bind(self):
        original = deepcopy(self.baseline)
        result = self.export()
        self.assertEqual(result['Version'], 2)
        self.assertEqual(result['Episodes'][:173], original['Episodes'])
        self.assertEqual([e['Number'] for e in result['Episodes'][173:]], [4, 5, 6])
        for entry in result['Episodes'][173:]:
            self.assertNotIn('Alternate', entry)
            self.assertEqual(entry['DisplayOnly']['ScryerBinding'], 'disputed')
        result['Episodes'][0]['Alternate'].clear()
        self.assertEqual(self.baseline, original)
        self.assertRaises(ValueError, self.export, reviewed='changed')
        self.assertRaises(ValueError, self.export, history=[[{'PlayCount': 1}]])
        self.assertNotEqual(tool['export_digest']('digest', original), tool['export_digest']('digest', result))

    def test_refuse_scope_and_overlap(self):
        pair = self.review.pairs[0]
        for change in (dict(Admin=uuid4().hex), dict(Server='other'), dict(Series=uuid4().hex),
                       dict(Version=2), dict(Episodes=self.baseline['Episodes'][:-1])):
            with patch.dict(self.baseline, change):
                self.assertRaises(ValueError, self.export)
        for change in (dict(Old=pair.new), dict(New=pair.old), dict(Season=18, Number=4),
                       dict(Replacement=pair.replacement), dict(DisplayOnly={})):
            with patch.dict(self.baseline['Episodes'][0], change):
                self.assertRaises(ValueError, self.export)
        self.review = replace(self.review, pairs=(replace(pair, old_ticks=101), *self.review.pairs[1:]))
        self.assertRaises(ValueError, self.export)


if __name__ == '__main__':
    unittest.main()
