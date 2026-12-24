import unittest
from uuid import UUID

from identity import checked_bindings


class BindingTests(unittest.TestCase):
    first = ("series-a", "round", "4", str(UUID(int=1)))
    second = ("series-b", "round", "4", str(UUID(int=2)))

    def test_scoped_replay_and_reordering(self):
        rows = [self.first, self.second]
        expected = checked_bindings([], rows)
        self.assertEqual(len(expected), 2)
        self.assertEqual(checked_bindings(rows, reversed(rows)), expected)

    def test_batch_conflict_never_changes_previous_bindings(self):
        previous = [self.first]
        with self.assertRaises(ValueError):
            checked_bindings(previous, [self.second, (*self.first[:3], self.second[3])])
        self.assertEqual(previous, [self.first])

    def test_invalid_or_cross_type_identifiers(self):
        for item in [("s", "circuit", "4", self.first[3]), ("s", "round", " ", self.first[3]),
                     ("s", "round", "4", "bad"), ("s", "round", "4", str(UUID(int=0)))]:
            with self.assertRaises(ValueError):
                checked_bindings([self.first], [item])
