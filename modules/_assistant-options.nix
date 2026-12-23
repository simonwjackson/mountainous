{ lib, pkgs }:
let
  portsOption = voice: web: {
    voicePort = lib.mkOption {
      type = lib.types.port;
      default = voice;
    };
    webPort = lib.mkOption {
      type = lib.types.port;
      default = web;
    };
  };

  # Personal and Household instances use the same reviewed resources.
  resourceOptions = {
    remoteApps = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            title = lib.mkOption {
              type = lib.types.str;
              description = "The module's name in the assistant.";
            };
            url = lib.mkOption {
              type = lib.types.strMatching "https?://[^[:space:]]+";
              description = "The module's HTTP(S) MCP endpoint.";
            };
          };
        }
      );
      default = { };
      description = "Remote modules for this instance, by MCP server id. Only id, title and url are written to mcp-apps.json; the module manifest supplies its tools and risks. No local service is started and no remote port is waited on.";
    };
    skills = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        scryer = "/nix/var/nix/profiles/per-user/pi-assistant/skills/scryer";
      };
      description = "Shared skill directories linked into this assistant's own agent directory. Sources must be absolute paths containing SKILL.md.";
    };
    extensions = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      example = {
        ebay-seller = "/nix/store/...-pi-ebay-seller";
      };
      description = "Pi packages linked into this assistant's agent/extensions directory. Pi loads each one's package.json manifest. Their tools reach only this assistant.";
    };
    environmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "systemd EnvironmentFile entries for this assistant only, for extensions that read their secrets from the environment. systemd reads them as root, so nothing is copied into the home.";
    };
    credentials = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      example = {
        beszel-mcp-token = "/run/secrets/beszel-mcp-token";
      };
      description = "More secrets for this assistant, by name. Its tools read each one as $CREDENTIALS_DIRECTORY/<name>.";
    };
  };
in
{
  instances.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Run the personal/Household Pi instances and assistant-tsgo. Disabling pauses only these runtimes and their dependent alert responder; apps, users, credentials, persistent state and application profiles stay available.";
  };
  sharedPackages = lib.mkOption {
    type = lib.types.listOf lib.types.package;
    default = [ ];
    example = lib.literalExpression "[ pkgs.agent-browser pkgs.chromium ]";
    description = "Commands on every assistant's PATH: each person's and the Household's. Use it for the programs a shared skill runs.";
  };
  sharedSkills = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    default = { };
    example = {
      agents = "/nix/var/nix/profiles/per-user/pi-assistant/skills/agents";
    };
    description = "Skills linked into every assistant: each person's and the Household's. A source is an absolute path to one skill (it holds SKILL.md) or to a collection of skills (its subdirectories hold SKILL.md); Pi reads a collection recursively. An instance's own skills entry of the same name wins.";
  };
  people = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options =
          portsOption 4317 4318
          // resourceOptions
          // {
            github = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Give this person's assistant the fleet's GitHub token, so its gh and git act as the operator.";
            };
            logbook = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Give this person's assistant the training tools, which read and write this host's Logbook on loopback.";
            };
            defaultViews = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submodule {
                  options = {
                    tool = lib.mkOption { type = lib.types.str; };
                    input = lib.mkOption { type = lib.types.attrsOf (pkgs.formats.json { }).type; };
                  };
                }
              );
              default = { };
              description = "Temporary default launcher views for built-in MCP servers, by server id. Core validates the tool is read-only and accepts the input. Only input strings exactly matching $today or $today+/-Nd (N 0–366) expand to dates at open time, using the person's 03:00 day boundary.";
            };
            apps = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submodule {
                  options = {
                    enable = lib.mkOption {
                      type = lib.types.bool;
                      default = true;
                      description = "Run this app. Off stops and removes only its unit and its mcp-apps.json entry; its options, port, state directory and secrets stay, so turning it on again restores it.";
                    };
                    title = lib.mkOption {
                      type = lib.types.str;
                      description = "The app's name in the assistant, such as \"To-do board\".";
                    };
                    port = lib.mkOption {
                      type = lib.types.port;
                      description = "The app's loopback port.";
                    };
                    environment = lib.mkOption {
                      type = lib.types.attrsOf lib.types.str;
                      default = { };
                      description = "Non-secret configuration for this app.";
                    };
                    credentials = lib.mkOption {
                      type = lib.types.attrsOf lib.types.path;
                      default = { };
                      description = "Secrets loaded as systemd credentials, never copied to the app store.";
                    };
                    readOnlyTools = lib.mkOption {
                      type = lib.types.listOf lib.types.str;
                      default = [ ];
                      description = "Tools that only read. Core counts every other call as a change.";
                    };
                  };
                }
              );
              default = { };
              example = {
                todo-board = {
                  title = "To-do board";
                  port = 3170;
                  readOnlyTools = [
                    "list_todos"
                    "board_state"
                  ];
                };
              };
              description = "This person's own apps (assistant/apps, core ADR 0006), by package name. Each runs as this person's user on loopback, keeps its data in the person's state, and shows in their assistant through mcp-apps.json.";
            };
          };
      }
    );
    default = { };
    example = {
      simon = {
        voicePort = 4317;
        webPort = 4318;
      };
    };
    description = "Each person's own assistant, by name, with its loopback ports. Names sort alphabetically in the app's picker.";
  };
  household = portsOption 4337 4338 // resourceOptions;
  tailnet = lib.mkOption {
    type = lib.types.str;
    example = "example.ts.net";
  };
  tailnetName = lib.mkOption {
    type = lib.types.str;
    default = "assistant";
  };
  extraWebOrigins = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    example = [ "https://vela.example.ts.net" ];
    description = "More exact browser origins for ASSISTANT_WEB_ORIGINS, beside the assistant's own: other apps that call the assistant, such as Vela.";
  };
  homePlace = lib.mkOption {
    type = lib.types.str;
    description = "ASSISTANT_HOME_PLACE: name|latitude|longitude|timezone.";
  };
  cliproxyapiPort = lib.mkOption {
    type = lib.types.port;
    default = 8317;
  };
  cliproxyapiKeyFile = lib.mkOption { type = lib.types.path; };
  braveApiKeyFile = lib.mkOption { type = lib.types.path; };
  searchModel = lib.mkOption {
    type = lib.types.str;
    default = "gpt-5.6-luna";
  };
  speechUrl = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "An OpenAI-compatible speech service for the voice link.";
  };
  atlas = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.submodule {
        options.enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Run Atlas and advertise it to personal instances. Disabling retains its user, group and persistent state mount for a later explicit restore.";
        };
        options.port = lib.mkOption {
          type = lib.types.port;
          default = 3180;
          description = "Atlas's loopback port.";
        };
      }
    );
    default = null;
    description = "Atlas, the shared planning module. One service serves every person; each personal instance lists it in mcp-apps.json.";
  };
  groceries = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.submodule {
        options = {
          url = lib.mkOption {
            type = lib.types.str;
            example = "https://groceries.example.ts.net";
            description = "ASSISTANT_GROCERIES_BASE_URL: the groceries app's HTTPS origin.";
          };
          tokenFile = lib.mkOption {
            type = lib.types.path;
            description = "The shared service token. Every instance reads it as the groceries-service-token credential.";
          };
        };
      }
    );
    default = null;
    description = "The household groceries app, which the assistants call with a shared service token.";
  };
  lanes = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    description = "The model lanes a new home starts with.";
  };
  thinkingLevel = lib.mkOption {
    type = lib.types.enum [
      "off"
      "minimal"
      "low"
      "medium"
      "high"
      "xhigh"
    ];
    default = "medium";
    description = "The thinking level a new conversation starts with (Pi defaultThinkingLevel). Seeds a new home, and fills it into an existing home that has none.";
  };
  laneFallbacks = lib.mkOption {
    type = lib.types.attrsOf (lib.types.listOf lib.types.str);
    description = "Fallback models per lane. The core refuses a lanes file that leaves a lane out.";
  };
  mcpServers = lib.mkOption {
    type = lib.types.attrsOf (lib.types.listOf (pkgs.formats.json { }).type);
    readOnly = true;
    internal = true;
    description = "The MCP server entries written to each instance's mcp-apps.json.";
  };
  installedSkills = lib.mkOption {
    type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
    readOnly = true;
    internal = true;
    description = "The skills each instance links, by instance: sharedSkills with its own skills over them.";
  };
}
