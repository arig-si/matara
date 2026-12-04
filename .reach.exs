# See deps/reach/guides/overview.md and deps/reach/guides/configuration.md
[
  layers: [
    platform: [
      "Matara",
      "Matara.Encryption",
      "Matara.Repo",
      "Matara.Mailer",
      "Matara.Schema",
      "Matara.Text",
      "Matara.Work.Input",
      "Matara.Work.Page"
    ],
    access: [
      "Matara.Access.*"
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
      "Matara.Extensions.Extension",
      "Matara.Extensions"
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
      "Matara.Revisions",
      "Matara.Revisions.Revision",
      "Matara.Revisions.StationGroup",
      "Matara.Revisions.Station",
      "Matara.Revisions.Profile",
      "Matara.Revisions.Skill",
      "Matara.Revisions.MCPServers",
      "Matara.Revisions.Configuration",
      "Matara.Revisions.HarnessSettings",
      "Matara.Revisions.ExtensionData",
      "Matara.Revisions.UseCases.*",
      "Matara.Revisions.Queries.*"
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
      "Matara.Work.Run",
      "Matara.Work.Heartbeat",
      "Matara.Work.HeartbeatClock",
      "Matara.Work.Transcripts",
      "Matara.Work.TranscriptPart",
      "Matara.Work.Approvals",
      "Matara.Work.ApprovalRequest",
      "Matara.Work.ApprovalSession"
    ],
    cross_context: [
      "Matara.CrossContext"
    ],
    web: [
      "MataraWeb",
      "MataraWeb.*"
    ],
    ops: [
      "MataraOps.*",
      "Mix.Tasks.Matara.Bootstrap",
      "Matara.Application"
    ]
  ],
  deps: [
    forbidden: [
      {:platform, :access},
      {:platform, :accounts},
      {:platform, :storage},
      {:platform, :extensions},
      {:platform, :floors},
      {:platform, :revisions},
      {:platform, :work_orders},
      {:platform, :work_agents},
      {:platform, :cross_context},
      {:platform, :web},
      {:platform, :ops},
      {:access, :accounts},
      {:access, :storage},
      {:access, :extensions},
      {:access, :floors},
      {:access, :revisions},
      {:access, :work_orders},
      {:access, :work_agents},
      {:access, :cross_context},
      {:access, :web},
      {:access, :ops},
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
      {:accounts, :cross_context},
      {:accounts, :web},
      {:accounts, :ops},
      {:storage, :accounts},
      {:storage, :extensions},
      {:storage, :floors},
      {:storage, :revisions},
      {:storage, :work_orders},
      {:storage, :work_agents},
      {:storage, :cross_context},
      {:storage, :web},
      {:storage, :ops},
      {:extensions, :accounts},
      {:extensions, :storage},
      {:extensions, :floors},
      {:extensions, :revisions},
      {:extensions, :work_orders},
      {:extensions, :work_agents},
      {:extensions, :cross_context},
      {:extensions, :web},
      {:extensions, :ops},
      # Known violations, to be removed.
      {:floors, :revisions,
       except_edges: [
         {"Matara.Floors", "Matara.Revisions"},
         {"Matara.Floors", "Matara.Revisions.Revision"},
         {"Matara.Floors", "Matara.Revisions.UseCases.Skills"},
         {"Matara.Floors", "Matara.Revisions.Station"},
         {"Matara.Floors", "Matara.Revisions.StationGroup"},
         {"Matara.Floors.Floor", "Matara.Revisions.Configuration"},
         {"Matara.Floors.Floor", "Matara.Revisions.Revision"},
         {"Matara.Floors.Secrets", "Matara.Revisions"},
         {"Matara.Floors.Secrets", "Matara.Revisions.Configuration"}
       ]},
      # Known violations, to be removed.
      {:floors, :work_orders,
       except_edges: [
         {"Matara.Floors.Files", "Matara.Work"}
       ]},
      {:floors, :work_agents},
      {:floors, :cross_context},
      {:floors, :web},
      {:floors, :ops},
      {:revisions, :work_orders},
      {:revisions, :work_agents},
      {:revisions, :cross_context},
      {:revisions, :web},
      {:revisions, :ops},
      # Known violations, to be removed.
      {:work_orders, :work_agents,
       except_edges: [
         {"Matara.Work", "Matara.Work.ApprovalRequest"},
         {"Matara.History", "Matara.Work.ApprovalRequest"},
         {"Matara.Work", "Matara.Work.Approvals"},
         {"Matara.Work", "Matara.Work.Run"},
         {"Matara.Work.Transaction", "Matara.Work.ApprovalSession"},
         {"Matara.Work.Transaction", "Matara.Work.Approvals"},
         {"Matara.Work.Wanted", "Matara.Work.Heartbeat"}
       ]},
      {:work_orders, :cross_context},
      # Known violations, to be removed.
      {:work_orders, :web,
       except_edges: [
         {"Matara.Work.Item", "MataraWeb.Endpoint"}
       ]},
      {:work_orders, :ops},
      {:work_agents, :cross_context},
      {:work_agents, :web},
      {:work_agents, :ops},
      {:cross_context, :web},
      {:cross_context, :ops},
      {:web, :ops}
    ]
  ],
  checks: [
    source_paths: ["lib"],
    baseline: ".reach-baseline.json",
    layer_coverage: [
      require_all_modules: true,
      forbid_multiple_matches: true
    ]
  ]
]
