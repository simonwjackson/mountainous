# nixos-nx809j's GeoClue (its modules/gnss.nix: with a socket configured, no positions
# from other machines on the network), and closed-socket.patch: GeoClue 2.8.2 reads a
# closed NMEA socket in a loop, and never connects again.
{ geoclue2, closedSocket ? true }:
geoclue2.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ (if closedSocket then [ ./closed-socket.patch ] else [ ]);
  postPatch = (old.postPatch or "") + ''
    substituteInPlace src/gclue-nmea-source.c --replace-fail \
      '        if (priv->avahi_client) {' \
      '        if (gclue_config_get_nmea_socket (gclue_config_get_singleton ()) != NULL)
                    return;

            if (priv->avahi_client) {'
  '';
})
