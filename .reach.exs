# See deps/reach/guides/overview.md and deps/reach/guides/configuration.md
[
  layers: [
    acp: ["ACP", "ACP.*"],
    json_rpc: ["JSONRPC", "JSONRPC.*"],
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
      "Matara.OpenApiSchema.*",
      "Matara.Text",
      "Matara.Input",
      "Matara.Page",
      "Matara.RateLimit"
    ],
    event_store: ["Matara.EventStore"],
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
    workbench_providers: ["Matara.WorkbenchProviders", "Matara.WorkbenchProviders.*"],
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
    work_commands: [
      "Matara.Work",
      "Matara.Work.UseCases.*",
      "Matara.Work.WorkOrder",
      "Matara.Work.WorkOrder.*"
    ],
    work_projections: ["Matara.Work.Projections.*"],
    work: [
      "Matara.Work.AttachmentInput",
      "Matara.Work.Codec",
      "Matara.Work.Events.*",
      "Matara.Work.History",
      "Matara.Work.Ids",
      "Matara.Work.Inbox",
      "Matara.Work.InboxWording",
      "Matara.Work.Partition",
      "Matara.Work.Policy",
      "Matara.Work.Queries.*",
      "Matara.Work.Supervisor",
      "Matara.Work.Text",
      "Matara.Work.Views.*",
      "Matara.Work.Worker",
      "Matara.Work.WorkItemState",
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
  source: [
    forbidden_modules: ["Matara.ACP", "Matara.ACP.*"],
    forbidden_files: ["lib/matara/acp.ex", "lib/matara/acp/**"]
  ],
  deps: [
    mode: :allowlist,
    allowed: [
      acp: [:json_rpc],
      json_rpc: [],
      event_sourcing: [],
      platform: [:event_sourcing, :event_store],
      event_store: [:event_sourcing, :platform],
      access: [:event_sourcing, :platform, :event_store],
      accounts: [:event_sourcing, :platform, :event_store, :access],
      storage: [:event_sourcing, :platform, :event_store, :access],
      repositories: [:event_sourcing, :platform, :event_store, :access, :storage],
      extensions: [:event_sourcing, :platform, :event_store, :access],
      floors: [
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :extensions
      ],
      workbench_providers: [:platform, :access],
      revisions: [
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :extensions,
        :floors
      ],
      work_commands: [
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :repositories,
        :extensions,
        :floors,
        :revisions,
        :work_projections,
        :work
      ],
      work_projections: [
        :event_sourcing,
        :platform,
        :access,
        :accounts,
        :storage,
        :repositories,
        :extensions,
        :floors,
        :revisions,
        :work
      ],
      work: [
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :repositories,
        :extensions,
        :floors,
        :revisions,
        :work_commands,
        :work_projections
      ],
      runtime: [
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :repositories,
        :extensions,
        :floors,
        :revisions,
        :work_commands,
        :work_projections,
        :work
      ],
      cross_context: [
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :repositories,
        :extensions,
        :floors,
        :workbench_providers,
        :revisions,
        :work_commands,
        :work_projections,
        :work,
        :runtime
      ],
      web: [
        :json_rpc,
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :repositories,
        :extensions,
        :floors,
        :workbench_providers,
        :revisions,
        :work_commands,
        :work_projections,
        :work,
        :runtime,
        :cross_context
      ],
      ops: [
        :event_sourcing,
        :platform,
        :event_store,
        :access,
        :accounts,
        :storage,
        :repositories,
        :extensions,
        :floors,
        :workbench_providers,
        :revisions,
        :work_commands,
        :work_projections,
        :work,
        :runtime,
        :cross_context,
        :web
      ]
    ]
  ],
  calls: [
    forbidden: [
      {"*",
       [
         "EventSourcing.Streams.*",
         "EventSourcing.AggregateServer.*",
         "EventSourcing.AggregateSupervisor.execute"
       ], except: ["EventSourcing.*"]},
      {"Matara.*.Projections.*", ["Matara.*.UseCases.*", "Matara.EventStore.*"]},
      {["MataraWeb", "MataraWeb.*", "Matara.CrossContext", "Matara.CrossContext.*"],
       [
         "Matara.Floors.*.*",
         "Matara.WorkbenchProviders.*.*",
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
