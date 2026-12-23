{
  nixos.modules.vela-car = { config, ... }: {
    mountainous.features.vela.tailnet = config.mountainous.features.pi-assistant.tailnet;
    services.vela.settings = {
      origins =
        let
          at = name: "https://${name}.${config.mountainous.features.vela.tailnet}";
        in
        {
          pyxis = at "pyxis";
          ossicle = at "podcasts";
          assistant = at config.mountainous.features.pi-assistant.tailnetName;
          voice = at "voice";
          valhalla = at "valhalla";
          traccar = at "traccar-osmand";
        };
      photonUrl = "https://photon.komoot.io";
      # Traccar registers this device on its first report.
      traccarDeviceId = "vela";
      # Vela's default; raise it if turn sounds start late over Bluetooth.
      turnSoundLeadMs = 250;
      # The assistant serves each person's SurfaceLink under /people/<name>,
      # and voice-gateway answers Talk with that person's assistant model.
      assistantSurfacePath = "/people/simon/surface";
      talkModel = "simon";
      # Range = fuel level x tank size / recent consumption (Vela ADR 0012).
      # 62 L is the 2016 Mazda 6 figure from research; confirm it from the car.
      tankLitres = 62;
    };

  };
}
