"""Run with python3 to check the NixOS-specific script changes off-device."""

import os
from pathlib import Path
import runpy
import tempfile
import unittest


PORT = Path(__file__).parent


class PortTest(unittest.TestCase):
    def test_no_droidloom_leaves_linux_wakeup_sources_alone(self):
        net = runpy.run_path(str(PORT / 'sleep/nx809j-sleep'))['android_net']
        with tempfile.TemporaryDirectory() as directory:
            wakeup = Path(directory, 'wakeup')
            wakeup.write_text('enabled')
            net.__globals__.update(
                DROIDLOOM_SOCKET=str(Path(directory, 'absent.sock')),
                IPA_WAKEUP=str(wakeup),
                ALARM_WAKEUP=str(wakeup),
            )
            net(False, cable=False)
            self.assertEqual(wakeup.read_text(), 'enabled')

    def test_location_rules_use_only_valid_user_settings(self):
        privacy = runpy.run_path(str(PORT / 'privacy/nx809j-privacy-system'))
        switched_off = privacy['switched_off']
        with tempfile.TemporaryDirectory() as directory:
            switched_off.__globals__['USERS'] = directory
            settings = Path(directory, f'{os.getuid()}.json')
            settings.write_text('{"apps":{"location":{"org.gnome.Maps":false}}}')
            self.assertIn('[org.gnome.Maps]\nallowed=false',
                          privacy['geoclue_rules'](switched_off()))
            settings.write_text('{"apps":true}')
            self.assertEqual(switched_off(), set())
            settings.unlink()
            os.mkfifo(settings)
            self.assertEqual(switched_off(), set())

    def test_system_components_do_not_put_location_in_use(self):
        privacy = runpy.run_path(str(PORT / 'privacy/nx809j-privacy-system'))
        with tempfile.TemporaryDirectory() as directory:
            main = Path(directory, 'geoclue.conf')
            main.write_text('[agent]\nwhitelist=denial-portal\n\n'
                            '[automatic-timezoned]\nallowed=true\nsystem=true\nusers=326\n\n'
                            '[firefox]\nallowed=true\nsystem=false\nusers=\n')
            Path(directory, 'conf.d').mkdir()
            Path(directory, 'conf.d', '95-nx809j-privacy.conf').write_text(
                '[org.gnome.Maps]\nallowed=false\nsystem=false\nusers=\n')
            privacy['system_components'].__globals__['GEOCLUE_CONFIGS'] = (
                str(main), str(Path(directory, 'conf.d', '*.conf')))
            self.assertEqual(privacy['system_components'](), {'automatic-timezoned'})

            clients = object.__new__(privacy['Clients'])
            clients.system = privacy['system_components']()
            clients.clients = {'/c/1': {'app': 'automatic-timezoned', 'started': True}}
            self.assertFalse(clients.active())
            clients.clients['/c/2'] = {'app': 'firefox', 'started': True}
            self.assertTrue(clients.active())
            # A client that never gave a desktop id still counts.
            clients.clients = {'/c/3': {'started': True}}
            self.assertTrue(clients.active())


    def test_a_frozen_korri_game_is_not_sound_but_music_beside_it_is(self):
        sleep = runpy.run_path(str(PORT / 'sleep/nx809j-sleep'))
        game = 'korri-game-' + '0' * 32
        units = (f'Id={game}.service\nFreezerState=frozen\n\n'
                 'Id=korri-game-audio-' + '0' * 32 + '.service\nFreezerState=running\n')

        def run(args, timeout=5):
            return units if args[0] == 'systemctl' else ''

        sleep['korri_frozen_sinks'].__globals__['run'] = run
        self.assertEqual(sleep['korri_frozen_sinks'](), {game})

        modules = ('7\tmodule-null-sink\tsink_name=' + game + '\n'
                   '8\tmodule-loopback\tsource=' + game + '.monitor sink=out\n')
        inputs = [{'sink': 1, 'owner_module': None},
                  {'sink': 2, 'owner_module': '8'}]

        def pactl(*args):
            if args[:2] == ('list', 'modules'):
                return modules
            return __import__('json').dumps(inputs)

        playing = sleep['sink_playing']
        running = {'1': game, '2': 'out'}
        self.assertFalse(playing(pactl, running, {game}))
        self.assertTrue(playing(pactl, running, set()), 'a running game plays')
        inputs.append({'sink': 2, 'owner_module': None})
        self.assertTrue(playing(pactl, running, {game}), 'music beside it')
        self.assertTrue(playing(pactl, {'3': 'other'}, {game}),
                        'a running sink with no stream counts')


if __name__ == '__main__':
    unittest.main()
