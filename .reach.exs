# See deps/reach/guides/overview.md and deps/reach/guides/configuration.md
[
  layers: [
    acp: ["ACP", "ACP.*"],
    json_rpc: ["JSONRPC", "JSONRPC.*"],
    event_sourcing: ["EventSourcing", "EventSourcing.*"],
    shared_domain: [
      "Matara.Schema",
      "Matara.Text",
      "Matara.OpenApi",
      "TypeID",
      "ExOpenApiUtils.Mapper.TypeID",
      "Matara.Input",
      "Matara.Configuration",
      "Matara.Money",
      "Matara.Ids"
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
    access_app: ["Matara.Access", "Matara.Access.Tokens"],
    accounts_domain: [
      "Matara.Accounts.User",
      "Matara.Accounts.UserToken",
      "Matara.Accounts.UserPrincipal",
      "Matara.Accounts.RuntimePrincipal",
      "Matara.Accounts.Policy",
      "Matara.Accounts.Queries.*"
    ],
    accounts_app: [
      "Matara.Accounts",
      "Matara.Accounts.UserNotifier"
    ],
    files_domain: [
      "Matara.Files.File",
      "Matara.Files.Upload",
      "Matara.Files.Policy"
    ],
    files_app: ["Matara.Files"],
    repositories_domain: ["Matara.Repositories.Repository"],
    repositories_app: [
      "Matara.Repositories",
      "Matara.Repositories.GitStorage",
      "Matara.Repositories.GitStorage.*"
    ],
    extensions_domain: [
      "Matara.Extensions.Extension",
      "Matara.Extensions.Policy"
    ],
    extensions_app: ["Matara.Extensions"],
    floors_domain: [
      "Matara.Floors.Floor",
      "Matara.Floors.FloorFile",
      "Matara.Floors.Secret",
      "Matara.Floors.Policy",
      "Matara.Floors.Queries.*",
      "Matara.OpenApiSchema.FloorRequest",
      "Matara.OpenApiSchema.FloorSecretRequest",
      "Matara.OpenApiSchema.FloorSecretResponse",
      "Matara.OpenApiSchema.FloorResponse"
    ],
    floors_app: [
      "Matara.Floors",
      "Matara.Floors.UseCases.*"
    ],
    workbench_providers_domain: [
      "Matara.WorkbenchProviders.WorkbenchProvider",
      "Matara.WorkbenchProviders.FloorGrant",
      "Matara.WorkbenchProviders.WorkbenchProviderPrincipal"
    ],
    workbench_providers_app: [
      "Matara.WorkbenchProviders",
      "Matara.WorkbenchProviders.Workers.TokenCleanup"
    ],
    revisions_domain: [
      "Matara.Revisions.Revision",
      "Matara.Revisions.StationGroup",
      "Matara.Revisions.Station",
      "Matara.Revisions.Profile",
      "Matara.Revisions.SecretReferenceStatus",
      "Matara.Revisions.StationSetup",
      "Matara.Revisions.Skill",
      "Matara.Revisions.MCPServers",
      "Matara.Revisions.HarnessSettings",
      "Matara.Revisions.ExtensionData",
      "Matara.Revisions.Policy",
      "Matara.Revisions.Queries.*",
      "Matara.OpenApiSchema.ProfileRequest",
      "Matara.OpenApiSchema.ProfileResponse",
      "Matara.OpenApiSchema.RevisionRequest",
      "Matara.OpenApiSchema.RevisionResponse",
      "Matara.OpenApiSchema.StationRequest",
      "Matara.OpenApiSchema.StationResponse",
      "Matara.OpenApiSchema.HandoffDestinationRequest",
      "Matara.OpenApiSchema.HandoffDestinationResponse",
      "Matara.OpenApiSchema.RuntimeStationRequest",
      "Matara.OpenApiSchema.RuntimeStationResponse",
      "Matara.OpenApiSchema.SecretReferenceStatusRequest",
      "Matara.OpenApiSchema.SecretReferenceStatusResponse",
      "Matara.OpenApiSchema.StationSetupRequest",
      "Matara.OpenApiSchema.StationSetupResponse",
      "Matara.OpenApiSchema.StationGroupRequest",
      "Matara.OpenApiSchema.StationGroupResponse"
    ],
    revisions_app: [
      "Matara.Revisions",
      "Matara.Revisions.UseCases.*"
    ],
    work_domain: [
      "Matara.Work.WorkOrder",
      "Matara.Work.WorkOrder.*",
      "Matara.Work.Events.*",
      "Matara.Work.Codec",
      "Matara.Work.WorkItemState",
      "Matara.Work.InboxMessages",
      "Matara.Work.Policy",
      "Matara.Work.Text",
      "Matara.Work.Queries.*",
      "Matara.Work.Views.*",
      "Matara.Work.Worker",
      "Matara.OpenApiSchema.WorkOrderRequest",
      "Matara.OpenApiSchema.WorkOrderResponse",
      "Matara.OpenApiSchema.WorkOrderDetailRequest",
      "Matara.OpenApiSchema.WorkOrderDetailResponse",
      "Matara.OpenApiSchema.WorkItemRequest",
      "Matara.OpenApiSchema.WorkItemResponse",
      "Matara.OpenApiSchema.WorkItemListEntryRequest",
      "Matara.OpenApiSchema.WorkItemListEntryResponse",
      "Matara.OpenApiSchema.WorkItemDetailRequest",
      "Matara.OpenApiSchema.WorkItemDetailResponse",
      "Matara.OpenApiSchema.ChildWorkItemRequest",
      "Matara.OpenApiSchema.ChildWorkItemResponse",
      "Matara.OpenApiSchema.WorkItemAttachmentRequest",
      "Matara.OpenApiSchema.WorkItemAttachmentResponse",
      "Matara.OpenApiSchema.AskRequest",
      "Matara.OpenApiSchema.AskResponse",
      "Matara.OpenApiSchema.WorkOrderHistoryEntryRequest",
      "Matara.OpenApiSchema.WorkOrderHistoryEntryResponse",
      "Matara.OpenApiSchema.BlockerRequest",
      "Matara.OpenApiSchema.BlockerResponse"
    ],
    work_app: [
      "Matara.Work",
      "Matara.Work.Supervisor",
      "Matara.Work.UseCases.*",
      "Matara.Work.Projections.*",
      "Matara.Work.History",
      "Matara.Work.Partition",
      "Matara.Work.AttachmentInput"
    ],
    runtime_domain: [
      "Matara.Runtime.WorkItemRuns",
      "Matara.Runtime.Events.*",
      "Matara.Runtime.Codec",
      "Matara.Runtime.ApprovalRequest",
      "Matara.OpenApiSchema.ApprovalRequestRequest",
      "Matara.OpenApiSchema.ApprovalRequestResponse",
      "Matara.OpenApiSchema.RunnerApprovalRequestRequest",
      "Matara.OpenApiSchema.RunnerApprovalRequestResponse",
      "Matara.Runtime.TranscriptPart",
      "Matara.Runtime.RunReport",
      "Matara.Runtime.RunnerPrincipal",
      "Matara.Runtime.Policy",
      "Matara.Runtime.Queries.*",
      "Matara.Runtime.Views.*",
      "Matara.OpenApiSchema.ApprovalHistoryEntryRequest",
      "Matara.OpenApiSchema.ApprovalHistoryEntryResponse",
      "Matara.OpenApiSchema.CurrentRunRequest",
      "Matara.OpenApiSchema.CurrentRunResponse",
      "Matara.OpenApiSchema.RunRequest",
      "Matara.OpenApiSchema.RunResponse"
    ],
    runtime_app: [
      "Matara.Runtime",
      "Matara.Runtime.Supervisor",
      "Matara.Runtime.UseCases.*",
      "Matara.Runtime.EventHandlers.*",
      "Matara.Runtime.ApprovalHistory",
      "Matara.Runtime.Partition",
      "Matara.Runtime.RunStream",
      "Matara.Runtime.Watch",
      "Matara.Runtime.Workers.*"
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
      infrastructure: [:shared_domain, :files_domain],
      event_store: [:event_sourcing, :infrastructure],
      access_domain: [:shared_domain],
      access_app: [:infrastructure, :access_domain],
      accounts_domain: [:shared_domain, :access_domain],
      accounts_app: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :access_app,
        :accounts_domain
      ],
      files_domain: [:shared_domain, :access_domain],
      files_app: [:infrastructure, :files_domain],
      repositories_domain: [:shared_domain, :access_domain],
      repositories_app: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :files_app,
        :repositories_domain
      ],
      extensions_domain: [:access_domain],
      extensions_app: [:infrastructure, :extensions_domain],
      floors_domain: [:shared_domain, :access_domain],
      floors_app: [:shared_domain, :infrastructure, :access_domain, :files_app, :floors_domain],
      workbench_providers_domain: [:shared_domain, :access_domain],
      workbench_providers_app: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :access_app,
        :workbench_providers_domain
      ],
      revisions_domain: [:shared_domain, :access_domain, :extensions_domain, :floors_domain],
      revisions_app: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :files_domain,
        :files_app,
        :extensions_domain,
        :floors_app,
        :revisions_domain
      ],
      work_domain: [:event_sourcing, :shared_domain, :access_domain],
      work_app: [
        :event_sourcing,
        :shared_domain,
        :infrastructure,
        :event_store,
        :access_domain,
        :accounts_app,
        :files_app,
        :repositories_app,
        :floors_app,
        :revisions_app,
        :work_domain
      ],
      runtime_domain: [:event_sourcing, :shared_domain, :access_domain],
      runtime_app: [
        :event_sourcing,
        :shared_domain,
        :infrastructure,
        :event_store,
        :access_domain,
        :access_app,
        :accounts_app,
        :extensions_domain,
        :extensions_app,
        :floors_app,
        :revisions_app,
        :work_domain,
        :work_app,
        :runtime_domain
      ],
      cross_context: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :access_app,
        :accounts_app,
        :repositories_app,
        :floors_domain,
        :floors_app,
        :workbench_providers_app,
        :revisions_app,
        :work_app,
        :runtime_domain,
        :runtime_app
      ],
      web: [
        :shared_domain,
        :infrastructure,
        :access_domain,
        :access_app,
        :accounts_domain,
        :accounts_app,
        :repositories_app,
        :extensions_domain,
        :extensions_app,
        :floors_domain,
        :floors_app,
        :workbench_providers_domain,
        :workbench_providers_app,
        :revisions_domain,
        :revisions_app,
        :work_domain,
        :work_app,
        :runtime_domain,
        :runtime_app,
        :cross_context
      ],
      ops: [
        :infrastructure,
        :event_store,
        :accounts_app,
        :extensions_app,
        :floors_app,
        :work_app,
        :runtime_app,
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
         "Matara.Accounts.User",
         "Matara.Accounts.UserToken",
         "Matara.Accounts.UserPrincipal",
         "Matara.Accounts.RuntimePrincipal",
         "Matara.Accounts.Policy",
         "Matara.Accounts.Queries.*",
         "Matara.Floors.Floor",
         "Matara.Floors.FloorFile",
         "Matara.Floors.Secret",
         "Matara.Floors.Policy",
         "Matara.Floors.Queries.*",
         "Matara.Files.File",
         "Matara.Files.Upload",
         "Matara.Files.Policy",
         "Matara.Repositories.Repository",
         "Matara.Extensions.Extension",
         "Matara.Extensions.Policy",
         "Matara.Revisions.Revision",
         "Matara.Revisions.StationGroup",
         "Matara.Revisions.Station",
         "Matara.Revisions.Profile",
         "Matara.Revisions.SecretReferenceStatus",
         "Matara.Revisions.StationSetup",
         "Matara.Revisions.Skill",
         "Matara.Revisions.MCPServers",
         "Matara.Revisions.HarnessSettings",
         "Matara.Revisions.ExtensionData",
         "Matara.Revisions.Policy",
         "Matara.Revisions.Queries.*",
         "Matara.WorkbenchProviders.WorkbenchProvider",
         "Matara.WorkbenchProviders.FloorGrant",
         "Matara.WorkbenchProviders.WorkbenchProviderPrincipal",
         "Matara.Work.WorkOrder",
         "Matara.Work.WorkOrder.*",
         "Matara.Work.Events.*",
         "Matara.Work.Codec",
         "Matara.Work.WorkItemState",
         "Matara.Work.InboxMessages",
         "Matara.Work.Policy",
         "Matara.Work.Text",
         "Matara.Runtime.WorkItemRuns",
         "Matara.Runtime.Events.*",
         "Matara.Runtime.Codec",
         "Matara.Runtime.ApprovalRequest",
         "Matara.OpenApiSchema.ApprovalRequestRequest",
         "Matara.OpenApiSchema.ApprovalRequestResponse",
         "Matara.OpenApiSchema.RunnerApprovalRequestRequest",
         "Matara.OpenApiSchema.RunnerApprovalRequestResponse",
         "Matara.Runtime.TranscriptPart",
         "Matara.Runtime.RunReport",
         "Matara.Runtime.RunnerPrincipal",
         "Matara.Runtime.Policy"
       ],
       [
         "Phoenix.PubSub.*",
         "Application.*_env",
         "Application.*_env!",
         "DateTime.utc_now"
       ]},
      {"Matara.*.Projections.*", ["Matara.*.UseCases.*", "Matara.EventStore.*"]},
      {"MataraWeb.CustomerMcp.*", ["MataraWeb.Rest.*"]},
      {["MataraWeb", "MataraWeb.*", "Matara.CrossContext", "Matara.CrossContext.*"],
       [
         "Matara.Access.*.*",
         "Matara.Accounts.*.*",
         "Matara.Files.*.*",
         "Matara.Extensions.*.*",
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
