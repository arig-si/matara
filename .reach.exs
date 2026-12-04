# Architecture policy for `mix reach.check --arch`.
#
# Each layer is a context of the map Matara is moving toward, lowest first.
# A context may depend on the contexts listed before it, never on those
# after it. The app services (access, accounts, storage, extensions) may
# depend only on platform (Repo, PubSub, Oban, Mailer and shared helpers),
# not on each other.
#
# Modules are assigned by where they belong in that map, not by where they
# live today. A facade that spans two contexts is assigned to the lower one.
#
# Violations that exist today are listed under `except_edges`, one
# caller module -> callee module per line, grouped by pair of contexts.
# Remove an entry when its violation is fixed. A new call along a listed
# module pair is not reported. The layer cycle those violations form is in
# .reach-baseline.json.
[
  layers: [
    platform: [
      "Matara",
      "Matara.Repo",
      "Matara.Mailer",
      "Matara.Release",
      "Matara.Schema",
      "Matara.Text",
      "Matara.Work.Input",
      "Matara.Work.Page"
    ],
    access: [
      "Matara.Accounts.AccessToken",
      "Matara.Accounts.Scope"
    ],
    accounts: [
      "Matara.Accounts",
      "Matara.Accounts.User",
      "Matara.Accounts.UserToken",
      "Matara.Accounts.UserNotifier"
    ],
    storage: [
      "Matara.Files",
      "Matara.Files.*"
    ],
    extensions: [
      "Matara.Floors.Extension",
      "Matara.Floors.Extensions"
    ],
    floors: [
      "Matara.Floors",
      "Matara.Floors.Floor",
      "Matara.Floors.Secret",
      "Matara.Floors.Secrets",
      "Matara.Floors.FloorFile",
      "Matara.Floors.Files",
      "Matara.Floors.HardDeleteFloor",
      "Matara.Floors.ScheduleFloorHardDeletes"
    ],
    revisions: [
      "Matara.Floors.Revision",
      "Matara.Floors.StationGroup",
      "Matara.Floors.Station",
      "Matara.Floors.Profile",
      "Matara.Floors.Skill",
      "Matara.Floors.Skills",
      "Matara.Floors.MCPServers",
      "Matara.Floors.Configuration",
      "Matara.Floors.HarnessSettings",
      "Matara.Floors.ExtensionData"
    ],
    work_orders: [
      "Matara.Work",
      "Matara.Work.Order",
      "Matara.Work.Item",
      "Matara.Work.Ask",
      "Matara.Work.Actions",
      "Matara.Work.Access",
      "Matara.Work.Transaction",
      "Matara.Work.Tree",
      "Matara.Work.Wanted",
      "Matara.Work.Rejection",
      "Matara.Work.SpendReport",
      "Matara.Work.Attachments",
      "Matara.Work.Repository",
      "Matara.Work.GitStorage",
      "Matara.Work.GitStorage.*",
      "Matara.Money",
      "Matara.History",
      "Matara.History.*",
      "Matara.Inbox",
      "Matara.Inbox.*"
    ],
    work_agents: [
      "Matara.RuntimeToken",
      "Matara.Work.Run",
      "Matara.Work.Heartbeat",
      "Matara.Work.HeartbeatClock",
      "Matara.Work.Transcripts",
      "Matara.Work.TranscriptPart",
      "Matara.Work.Approvals",
      "Matara.Work.ApprovalRequest",
      "Matara.Work.ApprovalSession"
    ],
    use_cases: [
      "Matara.AgentTools",
      "Matara.AgentTools.*"
    ],
    web: [
      "MataraWeb",
      "MataraWeb.*",
      "Matara.Application",
      "Mix.Tasks.Matara.Bootstrap"
    ]
  ],
  deps: [
    forbidden: [
      {:platform, :access},
      # Known violations, to be removed.
      {:platform, :accounts,
       except_edges: [
         {"Matara.Release", "Matara.Accounts"}
       ]},
      {:platform, :storage},
      {:platform, :extensions},
      # Known violations, to be removed.
      {:platform, :floors,
       except_edges: [
         {"Matara.Release", "Matara.Floors.Secrets"}
       ]},
      {:platform, :revisions},
      {:platform, :work_orders},
      {:platform, :work_agents},
      {:platform, :use_cases},
      {:platform, :web},
      {:access, :accounts},
      {:access, :storage},
      {:access, :extensions},
      {:access, :floors},
      {:access, :revisions},
      {:access, :work_orders},
      {:access, :work_agents},
      {:access, :use_cases},
      {:access, :web},
      # Known violations, to be removed.
      {:accounts, :access,
       except_edges: [
         {"Matara.Accounts", "Matara.Accounts.AccessToken"},
         {"Matara.Accounts", "Matara.Accounts.Scope"}
       ]},
      {:accounts, :storage},
      {:accounts, :extensions},
      {:accounts, :floors},
      {:accounts, :revisions},
      # Known violations, to be removed.
      {:accounts, :work_orders,
       except_edges: [
         {"Matara.Accounts", "Matara.Work.Access"},
         {"Matara.Accounts", "Matara.Work.Actions"},
         {"Matara.Accounts", "Matara.Work.Item"},
         {"Matara.Accounts", "Matara.Work.Transaction"}
       ]},
      # Known violations, to be removed.
      {:accounts, :work_agents,
       except_edges: [
         {"Matara.Accounts", "Matara.Work.Approvals"}
       ]},
      {:accounts, :use_cases},
      {:accounts, :web},
      {:storage, :access},
      {:storage, :accounts},
      {:storage, :extensions},
      {:storage, :floors},
      {:storage, :revisions},
      {:storage, :work_orders},
      {:storage, :work_agents},
      {:storage, :use_cases},
      {:storage, :web},
      {:extensions, :access},
      # Known violations, to be removed.
      {:extensions, :accounts,
       except_edges: [
         {"Matara.Floors.Extensions", "Matara.Accounts"}
       ]},
      {:extensions, :storage},
      # Known violations, to be removed.
      {:extensions, :floors,
       except_edges: [
         {"Matara.Floors.Extensions", "Matara.Floors"},
         {"Matara.Floors.Extensions", "Matara.Floors.Secrets"}
       ]},
      {:extensions, :revisions},
      {:extensions, :work_orders},
      {:extensions, :work_agents},
      {:extensions, :use_cases},
      {:extensions, :web},
      # Known violations, to be removed.
      {:floors, :revisions,
       except_edges: [
         {"Matara.Floors", "Matara.Floors.MCPServers"},
         {"Matara.Floors", "Matara.Floors.Profile"},
         {"Matara.Floors", "Matara.Floors.Revision"},
         {"Matara.Floors", "Matara.Floors.Skills"},
         {"Matara.Floors", "Matara.Floors.Station"},
         {"Matara.Floors", "Matara.Floors.StationGroup"},
         {"Matara.Floors.Floor", "Matara.Floors.Configuration"},
         {"Matara.Floors.Secrets", "Matara.Floors.Configuration"}
       ]},
      # Known violations, to be removed.
      {:floors, :work_orders,
       except_edges: [
         {"Matara.Floors", "Matara.Work.Item"},
         {"Matara.Floors.Files", "Matara.Work"}
       ]},
      {:floors, :work_agents},
      {:floors, :use_cases},
      {:floors, :web},
      {:revisions, :work_orders},
      {:revisions, :work_agents},
      {:revisions, :use_cases},
      {:revisions, :web},
      # Known violations, to be removed.
      {:work_orders, :work_agents,
       except_edges: [
         {"Matara.Work", "Matara.Work.ApprovalRequest"},
         {"Matara.Work", "Matara.Work.Approvals"},
         {"Matara.Work.Transaction", "Matara.Work.ApprovalSession"},
         {"Matara.Work.Transaction", "Matara.Work.Approvals"},
         {"Matara.Work.Wanted", "Matara.Work.Heartbeat"}
       ]},
      {:work_orders, :use_cases},
      {:work_orders, :web},
      {:work_agents, :use_cases},
      {:work_agents, :web},
      # Known violations, to be removed.
      {:use_cases, :web,
       except_edges: [
         {"Matara.AgentTools.Reads", "MataraWeb.Endpoint"},
         {"Matara.AgentTools.Repositories", "MataraWeb.Endpoint"},
         {"Matara.AgentTools.Repositories", "MataraWeb.GitController"}
       ]}
    ]
  ],
  checks: [
    source_paths: ["lib"],
    baseline: ".reach-baseline.json",
    layer_coverage: [
      require_all_modules: true,
      forbid_multiple_matches: true,
      ignore: []
    ]
  ]
]
