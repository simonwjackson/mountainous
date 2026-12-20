#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Read/replace/verify contracts against a stateful GraphQL transport."""
import copy
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('common', Path(__file__).with_name('media-scryer-common.py'))
common = importlib.util.module_from_spec(spec)
spec.loader.exec_module(common)


class LibraryRoundTripTests(unittest.TestCase):
    def setUp(self):
        self.api = common
        self.calls = []
        self.entry = dict(indexerId='auto', enabled=True, priority=1, categories=['5000'])
        self.settings = {key: None for key in self.api.SCALAR_OVERRIDES}
        self.settings.update({key + 'Override': None for key in (*self.api.SCALAR_OVERRIDES, *self.api.ROUTE_OVERRIDES)})
        self.settings.update(searchLanguages=['fr'], useSeasonFoldersOverride=False,
                             requestQualityProfileIdsOverride=['4k', '1080p'], folderChmodOverride='775',
                             downloadClientRoutingOverride=[dict(clientId='local', enabled=True)])
        self.library = dict(id='s', name='Simon Series', facet='SERIES', roots=[dict(path='/tv')], settings=self.settings)
        self.fail = None

    def graphql(self, operation, variables):
        if operation.startswith('mutation'):
            self.calls.append('write')
            payload = variables['input']
            self.assertEqual(set(payload), {'libraryId', 'settings'})
            self.assertEqual(payload['libraryId'], 's')
            self.assertNotIn('searchLanguages', payload['settings'])
            for key in self.api.SCALAR_OVERRIDES + tuple(self.api.ROUTE_OVERRIDES):
                self.settings[key + 'Override'] = payload['settings'].get(key)
            if self.fail == 'timeout':
                raise TimeoutError
            if self.fail == 'drift':
                self.settings['requestQualityProfileIdsOverride'] = None
            return dict(updateLibrary=dict(id='s'))
        self.calls.append('read')
        keys = (*self.api.SCALAR_OVERRIDES, *self.api.ROUTE_OVERRIDES, 'searchLanguages')
        return dict(schema=dict(inputFields=[dict(name=k) for k in keys]), libraries=[copy.deepcopy(self.library)],
                    indexers=[dict(id='auto', isEnabled=True, enableAutoSearch=True)], users=[],
                    indexerRouting=[dict(self.entry, indexerId='interactive')])

    def apply(self):
        return self.api.add_indexers(self.graphql, 'Simon Series', [self.entry])

    def test_stale_rollback_cannot_overwrite_new_settings(self):
        receipt = self.apply()
        self.settings['folderChmodOverride'] = '750'
        with self.assertRaisesRegex(ValueError, 'refusing rollback'):
            self.api.rollback_indexers(self.graphql, receipt)
        self.assertEqual(self.calls, ['read', 'write', 'read', 'read'])

    def test_timeout_after_commit_observes_once(self):
        self.fail = 'timeout'
        with self.assertRaisesRegex(RuntimeError, 'readback expected'):
            self.apply()
        self.assertEqual(self.calls, ['read', 'write', 'read'])

    def test_partial_readback_is_not_success_or_a_reason_to_retry(self):
        self.fail = 'drift'
        with self.assertRaisesRegex(RuntimeError, 'unexpected library readback'):
            self.apply()
        self.assertEqual(self.calls, ['read', 'write', 'read'])

    def test_existing_override_and_new_download_settings_survive(self):
        original = [dict(self.entry, indexerId='other')]
        self.settings['indexerRoutingOverride'] = original
        self.settings['downloadClientRoutingOverride'][0]['category'] = 'new'
        receipt = self.apply()
        self.assertEqual(self.settings['indexerRoutingOverride'], [self.entry] + original)
        self.api.rollback_indexers(self.graphql, receipt)
        self.assertEqual(self.settings['indexerRoutingOverride'], original)
        self.assertEqual(self.settings['downloadClientRoutingOverride'][0]['category'], 'new')
        self.assertEqual(self.calls, ['read', 'write', 'read'] * 2)

    def test_unapproved_target_and_missing_override_fail_closed(self):
        with self.assertRaises(ValueError):
            self.api.add_indexers(self.graphql, 'Laure Series', [self.entry])
        del self.settings['requestQualityProfileIdsOverride']
        with self.assertRaises(ValueError):
            self.apply()
        self.assertEqual(self.calls, ['read'])


if __name__ == '__main__':
    unittest.main()
