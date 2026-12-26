# Central registry of Nix build machines.
#
# An entry states what a machine can build, not who may use it. Reachability is a
# property of a pair of machines — the client's root needs a key the builder
# accepts — so each host names the builders it can actually reach in
# mountainous.features.nix-builders.use.
#
# Fuji and Yari build nothing since 2026-12-25 (Simon). Aka builds for ARM too,
# under QEMU. This is a copy of the registry on main-candidate
# (modules/fleet/builds/build-federation.nix, `nix eval --json .#fleet`).
{
  # Aka runs cairn's build federation (modules/build-federation.nix):
  # user simon, and Zao's legacy root key may only run the builder gate, which
  # then runs the Nix daemon at idle priority under a memory limit. maxJobs
  # follows the federation's rule of one build per four threads; each build
  # there uses at most four cores. Aka is also the Korri streaming source, so
  # its own memory limit leaves room for a stream.
  aka = {
    system = "x86_64-linux";
    sshUser = "simon";
    maxJobs = 3;
    speedFactor = 4;
    supportedFeatures = ["big-parallel" "benchmark" "kvm" "nixos-test"];
    publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUkzOS8waWJnalJyVHBBSGdEdTJvQkRVUHdFQy83bUJ3ZXkzS203Wk5SNXogcm9vdEBha2EK";
  };

  # Aka's ARM builds, in slots of their own: Nix counts slots per host name.
  # The name is an SSH alias for Aka (nixos.nix). No KVM under QEMU.
  aka-aarch64-linux = {
    host = "aka";
    system = "aarch64-linux";
    sshUser = "simon";
    maxJobs = 2;
    speedFactor = 1;
    supportedFeatures = ["big-parallel" "benchmark"];
    publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUkzOS8waWJnalJyVHBBSGdEdTJvQkRVUHdFQy83bUJ3ZXkzS203Wk5SNXogcm9vdEBha2EK";
  };

  # Unzen builds nothing since 2026-12-24: it overheated and froze while it
  # built (cairn modules/no-builds.nix). It is no builder.

  zao = {
    system = "x86_64-linux";
    sshUser = "simonwjackson";
    # The chats come first there.
    maxJobs = 1;
    speedFactor = 1;
    supportedFeatures = ["big-parallel" "benchmark" "kvm" "nixos-test"];
    publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUN1VmZOd25EYmZuY2ZKbjBybXhucGJ1STRBdXd3VElOYzg2NGVzU2ptcXYgcm9vdEB6YW8K";
  };
}
