import json
import time

from limits import Limits, Range


class BaselineTests:
    def test_idle_start_learns_before_first_choice(self):
        limits, cpu, gpu = self.requests()
        proxy = self.serving(limits)
        self.assertFalse(limits.journal.exists())
        gpu.cap.write_text('826000')
        state = json.loads(proxy.Apply(0, 0, 100, 0, 100))
        self.assertFalse(state['domains'][-1]['waiting'])
        self.assertEqual(gpu.user(), 160000)
        self.assertEqual(json.loads(limits.journal.read_text())['gpu'], [1200000, 160000])
        gpu.cap.write_text('0')
        proxy.Reset()
        self.assertEqual(gpu.user(), 1200000)

    def test_monitor_forgets_hidden_foreign_write(self):
        limits, cpu, gpu = self.requests()
        proxy = self.serving(limits)
        gpu.cap.write_text('826000')
        gpu.maximum.write_text('967000000')
        time.sleep(0.4)
        state = json.loads(proxy.Apply(0, 0, 100, 0, 100))
        self.assertTrue(state['domains'][-1]['waiting'])
        self.assertEqual(gpu.user(), 967000)
        gpu.cap.write_text('0')
        proxy.Reset()
        self.assertEqual(gpu.user(), 967000)

    def test_restart_warm_needs_an_unmasked_sample(self):
        limits, cpu, gpu = self.requests()
        self.assertFalse(limits.learn())
        gpu.cap.write_text('826000')
        limits = Limits(self.root, limits.journal, limits.domains)
        self.assertTrue(limits.learn())
        limits.apply(Range(0))
        self.assertEqual(limits.waiting, {'gpu'})
        self.assertEqual(gpu.user(), 1200000)
        limits.restore()
        gpu.cap.write_text('0')
        self.assertFalse(limits.learn())
        gpu.cap.write_text('826000')
        limits.apply(Range(0))
        self.assertEqual(gpu.user(), 160000)

    def test_reset_learns_for_next_warm_choice(self):
        limits, cpu, gpu = self.requests()
        limits.apply(Range(50))
        limits.restore()
        gpu.cap.write_text('826000')
        limits.apply(Range(0))
        self.assertFalse(limits.waiting)
        self.assertEqual(gpu.user(), 160000)
        gpu.cap.write_text('0')
        limits.restore()
        self.assertEqual(gpu.user(), 1200000)

    def test_cool_foreign_limit_invalidates_learning(self):
        limits, cpu, gpu = self.requests()
        limits.state()
        gpu.maximum.write_text('967000000')
        limits.state()
        gpu.cap.write_text('826000')
        limits.apply(Range(0))
        self.assertEqual(limits.waiting, {'gpu'})
        self.assertEqual(gpu.user(), 967000)
