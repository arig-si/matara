# See deps/reach/guides/overview.md and deps/reach/guides/configuration.md
[
  layers: [
    event_sourcing: ["EventSourcing", "EventSourcing.*"],
    platform: [
      "Matara",
      "Matara.Configuration",
      "Matara.Environment",
      "Matara.Encryption",
      "Matara.Repo",
      "Matara.Mailer",
      "Matara.Swoosh.NullAdapter",
      "Matara.Schema",
      "Matara.Text",
      "Matara.Input",
      "Matara.Page",
      "Matara.RateLimit",
      "Matara.EventStore"
    ],
    access: [
      "Matara.Access.*"
    ],
    accounts: [
      "Matara.Accounts",
      "Matara.Accounts.Policy",
      "Matara.Accounts.User",
      "Matara.Accounts.UserPrincipal",
      "Matara.Accounts.RuntimePrincipal",
      "Matara.Accounts.UserToken",
      "Matara.Accounts.UserNotifier"
    ],
    storage: [
      "Matara.Files",
      "Matara.Files.*"
    ],
    repositories: [
      "Matara.Repositories",
      "Matara.Repositories.*"
    ],
    extensions: [
      "Matara.Extensions.Extension",
      "Matara.Extensions",
      "Matara.Extensions.Policy"
    ],
    floors: [
      "Matara.Floors",
      "Matara.Floors.Policy",
      "Matara.Floors.Floor",
      "Matara.Floors.Secret",
      "Matara.Floors.FloorFile",
      "Matara.Floors.UseCases.*",
      "Matara.Floors.Queries.*"
    ],
    revisions: [
      "Matara.Revisions",
      "Matara.Revisions.Policy",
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
      "Matara.Work.*",
      "Matara.Money"
    ],
    runtime: [
      "Matara.Runtime",
      "Matara.Runtime.*"
    ],
    cross_context: [
      "Matara.CrossContext",
      "Matara.CrossContext.HardDeleteFloor",
      "Matara.CrossContext.ScheduleFloorHardDeletes"
    ],
    web: [
      "MataraWeb",
      "MataraWeb.*"
    ],
    ops: [
      "MataraOps.*",
      "Mix.Tasks.Matara.*",
      "Matara.Application"
    ]
  ],
  deps: [
    forbidden: [
      {:event_sourcing, :platform},
      {:event_sourcing, :access},
      {:event_sourcing, :accounts},
      {:event_sourcing, :storage},
      {:event_sourcing, :repositories},
      {:event_sourcing, :extensions},
      {:event_sourcing, :floors},
      {:event_sourcing, :revisions},
      {:event_sourcing, :work},
      {:event_sourcing, :runtime},
      {:event_sourcing, :cross_context},
      {:event_sourcing, :web},
      {:event_sourcing, :ops},
      {:platform, :access},
      {:platform, :accounts},
      {:platform, :storage},
      {:platform, :repositories},
      {:platform, :extensions},
      {:platform, :floors},
      {:platform, :revisions},
      {:platform, :work},
      {:platform, :runtime},
      {:platform, :cross_context},
      {:platform, :web},
      {:platform, :ops},
      {:access, :accounts},
      {:access, :storage},
      {:access, :repositories},
      {:access, :extensions},
      {:access, :floors},
      {:access, :revisions},
      {:access, :work},
      {:access, :runtime},
      {:access, :cross_context},
      {:access, :web},
      {:access, :ops},
      {:accounts, :storage},
      {:accounts, :repositories},
      {:accounts, :extensions},
      {:accounts, :floors},
      {:accounts, :revisions},
      {:accounts, :work},
      {:accounts, :runtime},
      {:accounts, :cross_context},
      {:accounts, :web},
      {:accounts, :ops},
      {:storage, :accounts},
      {:storage, :repositories},
      {:storage, :extensions},
      {:storage, :floors},
      {:storage, :revisions},
      {:storage, :work},
      {:storage, :runtime},
      {:storage, :cross_context},
      {:storage, :web},
      {:storage, :ops},
      {:repositories, :accounts},
      {:repositories, :extensions},
      {:repositories, :floors},
      {:repositories, :revisions},
      {:repositories, :work},
      {:repositories, :runtime},
      {:repositories, :cross_context},
      {:repositories, :web},
      {:repositories, :ops},
      {:extensions, :accounts},
      {:extensions, :storage},
      {:extensions, :repositories},
      {:extensions, :floors},
      {:extensions, :revisions},
      {:extensions, :work},
      {:extensions, :runtime},
      {:extensions, :cross_context},
      {:extensions, :web},
      {:extensions, :ops},
      {:floors, :revisions},
      {:floors, :repositories},
      {:floors, :work},
      {:floors, :runtime},
      {:floors, :cross_context},
      {:floors, :web},
      {:floors, :ops},
      {:revisions, :repositories},
      {:revisions, :work},
      {:revisions, :runtime},
      {:revisions, :cross_context},
      {:revisions, :web},
      {:revisions, :ops},
      {:work, :runtime},
      {:work, :cross_context},
      {:work, :web},
      {:work, :ops},
      {:runtime, :cross_context},
      {:runtime, :web},
      {:runtime, :ops},
      {:cross_context, :web},
      {:cross_context, :ops},
      {:web, :ops}
    ]
  ],
  calls: [
    forbidden: [
      {["MataraWeb", "MataraWeb.*", "Matara.CrossContext", "Matara.CrossContext.*"],
       [
         "Matara.Floors.*.*",
         "Matara.Revisions.*.*",
         "Matara.Repositories.*.*",
         "Matara.Work.*.*",
         "Matara.Runtime.*.*"
       ]},
      {["Matara.Runtime", "Matara.Runtime.*"],
       [
         "Matara.Work.*.*",
         "Matara.Revisions.*.*",
         "Matara.Floors.*.*",
         "Matara.Revisions.stations",
         "Matara.Revisions.revisions",
         "Matara.Floors.floors_including_deleted"
       ]}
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
