"""Only disposable snapshots. Exercise the read-only CLI and a real FK cascade."""
import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class Reconcile(unittest.TestCase):
    def test_partial_audit_cannot_hide_a_protected_sibling(self):
        self.episode('clean')
        old, new = self.episode('missing')
        self.watch(old)
        self.audit['stale'].pop()
        self.assertEqual(self.cli()['operations'], [])

    def test_no_new_history_does_not_justify_a_scan_after_ownership_drift(self):
        self.episode('moved')
        self.audit['titles']['moved']['owned'] = False
        self.assertEqual(self.cli()['operations'], [])

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.snapshot = Path(tmp.name) / 'fixture.db'
        self.db = sqlite3.connect(self.snapshot)
        self.addCleanup(self.db.close)
        self.db.executescript('''
            PRAGMA foreign_keys=ON;
            CREATE TABLE BaseItems(Id TEXT PRIMARY KEY,Path,Type,ParentIndexNumber,IndexNumber);
            CREATE TABLE BaseItemProviders(ItemId,ProviderId,ProviderValue);
            CREATE TABLE UserData(ItemId REFERENCES BaseItems(Id) ON DELETE CASCADE,
                UserId TEXT,CustomDataKey TEXT,Played,PlayCount,PlaybackPositionTicks,
                IsFavorite,LastPlayedDate,AudioStreamIndex,SubtitleStreamIndex,RetentionDate,
                FutureField,PRIMARY KEY(ItemId,UserId,CustomDataKey));
        ''')
        self.audit = dict(stale=[], files={}, titles={}, disk={}, episodes={})
        self.before = self.snapshot.with_suffix('.json')

    def episode(self, key, owner='simon', number=1):
        old, new = 'old-' + key, 'new-' + key
        tail = f'{key}/Season 7/S07E{number:02d}.mkv'
        previous, live = '/tv/' + tail, '/tv/' + owner + '/' + tail
        for item, path in [(old, previous), (new, live)]:
            self.db.execute('INSERT INTO BaseItems VALUES(?,?,?,?,?)',
                            (item, path, 'MediaBrowser.Controller.Entities.TV.Episode', 7, number))
            self.db.execute('INSERT INTO BaseItemProviders VALUES(?,?,?)', (item, 'Tvdb', key))
        self.audit['disk'][live] = 123
        self.audit['titles'][key] = dict(library=owner + '-series', owned=True,
                                         folder='/tv/' + owner + '/' + key)
        self.audit['files'][live] = dict(valid=True, id=key, role='primary', title=key,
                                         jellyfin=[new], episodes=[key])
        self.audit['episodes'][key] = dict(title=key, files=[key])
        self.audit['stale'].append(dict(item=old, path=previous, candidate=new))
        return old, new

    def watch(self, item, user='viewer', key='provider', value='retain'):
        self.db.execute('INSERT INTO UserData VALUES(?,?,?,1,3,123,1,NULL,2,4,NULL,?)',
                        (item,user,key,value))

    def cli(self, verify=False, exit_code=0):
        self.db.commit()
        original = self.snapshot.read_bytes()
        args = [sys.executable, 'media-custody-reconcile.py', str(self.snapshot), '/tv']
        if verify:
            args.extend(['--verify', str(self.before)])
        result = subprocess.run(args, input=json.dumps(self.audit), capture_output=True,
                                text=True, timeout=4)
        self.assertEqual(result.returncode, exit_code, result.stderr)
        self.assertEqual(self.snapshot.read_bytes(), original)
        return json.loads(result.stdout)

    def test_history_is_per_user_and_key_not_per_item(self):
        old, new = self.episode('show')
        for item in [old, new]:
            self.watch(item)
        self.watch(old, key='legacy')
        self.watch(old, user='other')
        self.watch(new, user='other', value='changed')
        self.watch(new, user='destination')
        plan = self.cli()
        row = plan['items'][0]
        self.assertEqual(row['decision'], 'protect-history')
        self.assertEqual(sorted(pair['comparison'] for pair in row['history']),
                         ['different', 'identical', 'new-only', 'old-only'])
        conflict, = [pair for pair in row['history'] if pair['comparison'] == 'different']
        self.assertEqual(conflict['old']['FutureField'], 'retain')
        self.assertEqual(conflict['new']['FutureField'], 'changed')
        self.assertEqual(plan['operations'], [])
    def test_partial_identity_and_history_block_the_scan_even_for_safe_siblings(self):
        old, new = self.episode('rename')
        self.db.execute("UPDATE BaseItems SET Path='/tv/simon/rename/Season 7/other.mkv' WHERE Id=?", (new,))
        self.audit['stale'][-1]['candidate'] = None
        old, new = self.episode('old-only')
        self.watch(old)
        old, new = self.episode('conflict')
        self.db.execute("UPDATE BaseItemProviders SET ProviderValue='wrong' WHERE ItemId=?", (old,))
        self.episode('clean')
        result = self.cli()
        self.assertEqual(result['counts'], {'protect-identity': 2, 'protect-history': 1, 'no-old-history': 1})
        self.assertEqual(result['operations'], [])

    def test_verify_safe_disposable_catalog_after_cascade_and_detect_later_drift(self):
        old, new = self.episode('clean')
        self.watch(new, user='destination')
        covered, live = self.episode('covered', owner='family')
        for item in [covered, live]:
            self.watch(item)
            self.watch(item, key='legacy')
        plan = self.cli()
        self.assertEqual(plan['counts'], {'covered': 1, 'no-old-history': 1})
        self.assertEqual([op['method'] for op in plan['operations']], ['GET','GET','POST'])
        self.assertEqual(plan['operations'][-1]['path'], '/Library/Media/Updated')
        self.assertEqual(plan['operations'][-1]['body']['Updates'], [
            {'Path': row['path'], 'UpdateType': 'Deleted'} for row in self.audit['stale']])
        self.before.write_text(json.dumps(plan))
        self.assertFalse(self.cli(verify=True, exit_code=1)['verified'])
        # Model only the catalog postcondition. Never issue a media DELETE.
        self.db.execute('DELETE FROM BaseItems WHERE Id IN (?,?)', (old,covered))
        self.audit['stale'] = []
        self.assertTrue(self.cli(verify=True)['verified'])
        self.db.execute('UPDATE UserData SET FutureField=NULL WHERE ItemId=?', (new,))
        self.assertFalse(self.cli(verify=True, exit_code=1)['verified'])


if __name__ == '__main__':
    unittest.main()
