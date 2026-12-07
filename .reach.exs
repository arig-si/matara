# See deps/reach/guides/overview.md and deps/reach/guides/configuration.md
[
  layers: [
    platform: [
      "Matara",
      "Matara.Configuration",
      "Matara.Encryption",
      "Matara.Repo",
      "Matara.Mailer",
      "Matara.Schema",
      "Matara.Text",
      "Matara.Input",
      "Matara.Page",
      "Matara.EventStore",
      "Matara.EventStore.*"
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
      "Matara.Floors.FloorFile",
      "Matara.Floors.UseCases.*",
      "Matara.Floors.Queries.*"
    ],
    revisions: [
      "Matara.Revisions",
      "Matara.Revisions.Revision",
      "Matara.Revisions.StationGroup",
      "Matara.Revisions.Station",
      "Matara.Revisions.Profile",
      "Matara.Revisions.Skill",
      "Matara.Revisions.MCPServers",
      "Matara.Revisions.HarnessSettings",
      "Matara.Revisions.ExtensionData",
      "Matara.Revisions.UseCases.*",
      "Matara.Revisions.Queries.*"
    ],
    work: [
      "Matara.Work",
      "Matara.Work.Order",
      "Matara.Work.Item",
      "Matara.Work.Ask",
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
      "Matara.Work.Event",
      "Matara.Work.Events",
      "Matara.Work.Inbox",
      "Matara.Work.InboxWording",
      "Matara.Work.HeartbeatClock",
      "Matara.Work.TranscriptPart",
      "Matara.Work.ApprovalClosing",
      "Matara.Work.ApprovalRequest",
      "Matara.Work.ApprovalSession",
      "Matara.Work.UseCases.*",
      "Matara.Work.Queries.*",
      "Matara.Work.Ids",
      "Matara.Work.WorkOrder",
      "Matara.Work.WorkOrder.Params",
      "Matara.Work.WorkOrder.WorkItem",
      "Matara.Work.Events.*",
      "Matara.Work.Evented",
      "Matara.Work.Evented.Codec",
      "Matara.Work.Evented.Partition",
      "Matara.Work.Views.*"
    ],
    cross_context: [
      "Matara.CrossContext",
      "Matara.CrossContext.HardDeleteFloor",
      "Matara.CrossContext.OrdersScreen",
      "Matara.CrossContext.ScheduleFloorHardDeletes"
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
      {:platform, :work},
      {:platform, :cross_context},
      {:platform, :web},
      {:platform, :ops},
      {:access, :accounts},
      {:access, :storage},
      {:access, :extensions},
      {:access, :floors},
      {:access, :revisions},
      {:access, :work},
      {:access, :cross_context},
      {:access, :web},
      {:access, :ops},
      {:accounts, :storage},
      {:accounts, :extensions},
      {:accounts, :floors},
      {:accounts, :revisions},
      {:accounts, :work},
      {:accounts, :cross_context},
      {:accounts, :web},
      {:accounts, :ops},
      {:storage, :accounts},
      {:storage, :extensions},
      {:storage, :floors},
      {:storage, :revisions},
      {:storage, :work},
      {:storage, :cross_context},
      {:storage, :web},
      {:storage, :ops},
      {:extensions, :accounts},
      {:extensions, :storage},
      {:extensions, :floors},
      {:extensions, :revisions},
      {:extensions, :work},
      {:extensions, :cross_context},
      {:extensions, :web},
      {:extensions, :ops},
      {:floors, :revisions},
      {:floors, :work},
      {:floors, :cross_context},
      {:floors, :web},
      {:floors, :ops},
      {:revisions, :work},
      {:revisions, :cross_context},
      {:revisions, :web},
      {:revisions, :ops},
      {:work, :cross_context},
      {:work, :web},
      {:work, :ops},
      {:cross_context, :web},
      {:cross_context, :ops},
      {:web, :ops}
    ]
  ],
  calls: [
    forbidden: [
      {["MataraWeb", "MataraWeb.*", "Matara.CrossContext", "Matara.CrossContext.*"],
       ["Matara.Floors.*.*", "Matara.Revisions.*.*", "Matara.Work.*.*"]}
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
