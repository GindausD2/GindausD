import sys
import unittest
from pathlib import Path
from unittest.mock import patch

import cloudkit_development as ck

ORIGINAL = '''DEFINE SCHEMA
    RECORD TYPE Users (
        roles LIST<INT64>,
        GRANT READ TO "_world"
    );
    RECORD TYPE OtherApp (example STRING);
'''


class MaxSchemaTests(unittest.TestCase):
    def test_preserves_existing_types_and_indexes(self):
        result = ck.prepare(ORIGINAL)
        self.assertTrue(result.startswith(ORIGINAL))
        self.assertNotIn("GRANT", result[len(ORIGINAL):])
        self.assertEqual(result, ck.prepare(result))
        rows = ck.types(result)
        fields = {name: ck.fields(rows[name]) for name in ck.NAMES}
        self.assertEqual(fields, {
            "MaxThought": {"___recordID": "REFERENCE QUERYABLE", "payload": "BYTES"},
            "MaxThoughtAccount": {"scope": "STRING"},
            "MaxMacPresence": {"scope": "STRING", "seen": "TIMESTAMP"},
            "MaxSkillExchange": {"payload": "BYTES"},
            "MaxPadSnapshot": {"snapshot": "ENCRYPTED BYTES"},
            "MaxWatchRequest": {"payload": "ENCRYPTED BYTES"},
        })

    def test_only_missing_types_added(self):
        some = ORIGINAL + 'RECORD TYPE "MaxThoughtAccount" ("___etag" STRING, "scope" STRING);'
        updated = ck.prepare(some)
        self.assertTrue(updated.startswith(some))
        self.assertNotIn("MaxThoughtAccount", updated[len(some):])

    def test_rejects_conflicts_instead_of_replacing_types(self):
        for conflict in ['MaxWatchRequest (payload BYTES)', 'MaxPadSnapshot (snapshot BYTES)',
                         'MaxThought (payload BYTES)', 'MaxSkillExchange (payload ENCRYPTED BYTES)',
                         'maxthoughtaccount (scope STRING)', 'MaxMacPresence (seen STRING)',
                         'MaxThoughtAccount (scope STRING, GRANT READ TO "_world")',
                         'MaxThoughtAccount (scope STRING, scope BYTES)']:
            with self.subTest(conflict=conflict), self.assertRaises(ValueError):
                ck.prepare(ORIGINAL + 'RECORD TYPE ' + conflict + ';')

    def test_rejects_invalid_export(self):
        for content in ['', 'DEFINE SCHEMA', ORIGINAL + ORIGINAL, ORIGINAL + 'RECORD TYPE Bad (']:
            with self.assertRaises(ValueError):
                ck.prepare(content)

    def test_cli_preview_does_not_write(self):
        with patch.object(sys, 'argv', ['ck']), patch.object(ck, 'fetch', return_value=ORIGINAL), \
             patch.object(ck.subprocess, 'run') as command, patch('builtins.print'):
            ck.main()
            command.assert_not_called()

    def test_changed_export_blocks_import(self):
        with patch.object(sys, 'argv', ['ck', '--apply']), patch('builtins.print'), \
             patch.object(ck, 'fetch', side_effect=[ORIGINAL, ORIGINAL + '\n']), \
             patch.object(ck.subprocess, 'run') as command:
            with self.assertRaisesRegex(ValueError, "changed"):
                ck.main()
            command.assert_not_called()

    def test_cli_import_only_targets_development_and_reads_back(self):
        commands = []
        def stub(args, check):
            self.assertTrue(check)
            self.assertEqual(args[3:9], ['--team-id', '56ZT72AZ82', '--container-id',
                                         'iCloud.com.gindausd.max', '--environment', 'development'])
            path = Path(args[-1])
            if args[2] == 'export-schema':
                path.write_text(ck.prepare(ORIGINAL) if 'import-schema' in commands else ORIGINAL)
            else:
                self.assertEqual(path.read_text(), ck.prepare(ORIGINAL))
            commands.append(args[2])
        with patch.object(sys, 'argv', ['ck', '--apply']), patch('builtins.print'), \
             patch.object(ck.subprocess, 'run', side_effect=stub):
            ck.main()
        self.assertEqual(commands, ['export-schema', 'export-schema', 'import-schema', 'export-schema'])
