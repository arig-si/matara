# See deps/reach/guides/overview.md and deps/reach/guides/configuration.md
[
  layers: [
    acp: ["ACP", "ACP.*"],
    json_rpc: ["JSONRPC", "JSONRPC.*"],
    event_sourcing: ["EventSourcing", "EventSourcing.*"],
    shared_domain: [
      "Matara.Schema",
      "Matara.Text",
      "Matara.Input",
      "Matara.Configuration",
      "Matara.Money"
    ],
    infrastructure: [
      "Matara",
      "Matara.Environment",
      "Matara.Encryption",
      "Matara.Repo",
      "Matara.Mailer",
      "Matara.Swoosh.NullAdapter",
      "Matara.Page",
      "Matara.RateLimit",
      "Matara.Files.Storage",
      "Matara.Files.Storage.Disk",
      "Matara.Files.Storage.S3"
    ],
    event_store: ["Matara.EventStore"],
    access_domain: [
      "Matara.Access.Scope",
      "Matara.Access.Principal",
      "Matara.Access.AccessToken"
    ],
    access_app: ["Matara.Access.Tokens"],
    accounts: [
      "Matara.Accounts",
      "Matara.Accounts.Policy",
      "Matara.Accounts.User",
      "Matara.Accounts.UserPrincipal",
      "Matara.Accounts.RuntimePrincipal",
      "Matara.Accounts.UserToken",
      "Matara.Accounts.UserNotifier"
    ],
    files_domain: [
      "Matara.Files.File",
      "Matara.Files.Policy"
    ],
    files_app: ["Matara.Files"],
    repositories: [
      "Matara.Repositories",
      "Matara.Repositories.*"
    ],
    extensions: [
      "Matara.Extensions.Extension",
      "Matara.Extensions",
      "Matara.Extensions.Policy"
    ],
    floors_domain: [
      "Matara.Floors.Floor",
      "Matara.Floors.FloorFile",
      "Matara.Floors.Secret",
      "Matara.Floors.Policy",
      "Matara.Floors.Queries.*",
      "Matara.OpenApiSchema.FloorRequest",
      "Matara.OpenApiSchema.FloorResponse"
    ],
    floors_app: [
      "Matara.Floors",
      "Matara.Floors.UseCases.*"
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
      "Matara.Revisions.Queries.*",
      "Matara.OpenApiSchema.StationGroupRequest",
      "Matara.OpenApiSchema.StationGroupResponse"
    ],
    work_commands: [
      "Matara.Work",
      "Matara.Work.Supervisor",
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
      "Matara.Work.Text",
      "Matara.Work.Views.*",
      "Matara.Work.Worker",
      "Matara.Work.WorkItemState"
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
      shared_domain: [],
      infrastructure: [:shared_domain],
      event_store: [:event_sourcing, :infrastructure],
      access_domain: [:shared_domain],
      access_app: [:infrastructure, :access_domain],
      accounts: [:shared_domain, :infrastructure, :access_domain, :access_app],
      files_domain: [:shared_domain, :access_domain],
      files_app: [:infrastructure, :files_domain],
      repositories: [:shared_domain, :infrastructure, :access_domain, :files_app],
      extensions: [:infrastructure, :access_domain],
      floors_domain: [:shared_domain, :access_domain],
      floors_app: [:shared_domain, :infrastructure, :access_domain, :files_app, :floors_domain],
      workbench_providers: [:shared_domain, :infrastructure, :access_domain, :access_app],
      revisions: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :files_app,
        :extensions,
        :floors_domain,
        :floors_app
      ],
      work_commands: [
        :event_sourcing,
        :shared_domain,
        :infrastructure,
        :event_store,
        :access_domain,
        :accounts,
        :repositories,
        :floors_app,
        :revisions,
        :work_projections,
        :work
      ],
      work_projections: [:event_sourcing, :accounts, :revisions, :work],
      work: [
        :event_sourcing,
        :shared_domain,
        :infrastructure,
        :event_store,
        :access_domain,
        :accounts,
        :files_app,
        :floors_app,
        :revisions
      ],
      runtime: [
        :event_sourcing,
        :shared_domain,
        :infrastructure,
        :event_store,
        :access_domain,
        :access_app,
        :accounts,
        :extensions,
        :floors_app,
        :revisions,
        :work_commands,
        :work
      ],
      cross_context: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :access_app,
        :accounts,
        :repositories,
        :floors_domain,
        :floors_app,
        :workbench_providers,
        :revisions,
        :work_commands,
        :runtime
      ],
      web: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :access_app,
        :accounts,
        :repositories,
        :extensions,
        :floors_domain,
        :floors_app,
        :workbench_providers,
        :revisions,
        :work_commands,
        :runtime,
        :cross_context
      ],
      ops: [
        :infrastructure,
        :event_store,
        :accounts,
        :extensions,
        :floors_app,
        :work_commands,
        :runtime,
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
      {[
         "Matara.Access.Scope",
         "Matara.Access.Principal",
         "Matara.Access.AccessToken",
         "Matara.Floors.Floor",
         "Matara.Floors.FloorFile",
         "Matara.Floors.Secret",
         "Matara.Floors.Policy",
         "Matara.Floors.Queries.*",
         "Matara.Files.File",
         "Matara.Files.Policy"
       ],
       [
         "Phoenix.PubSub.*",
         "Application.*_env",
         "Application.*_env!",
         "DateTime.utc_now"
       ]},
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
