defmodule MataraWeb.Router do
  use MataraWeb, :router

  import MataraWeb.UserAuth

  alias MataraWeb.Plugs.ApiAuth
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.V1
  alias OpenApiSpex.Plug.PutApiSpec
  alias OpenApiSpex.Plug.RenderSpec

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {MataraWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :extension_proxy do
    plug :fetch_session
    plug :fetch_live_flash
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug PutApiSpec, module: MataraWeb.Rest.ApiSpec
    plug :accept_rest_json
  end

  pipeline :require_user do
    plug ApiAuth, allow: [:user]
  end

  pipeline :require_user_or_worker do
    plug ApiAuth, allow: [:user, :worker]
  end

  pipeline :require_worker do
    plug ApiAuth, allow: [:worker]
  end

  pipeline :require_workbench_provider do
    plug MataraWeb.Plugs.WorkbenchProviderAuth
  end

  scope "/", MataraWeb, log: false do
    pipe_through :require_user

    match :*, "/mcp", CustomerMcp.Transport, []
  end

  scope "/work_orders/:id/git", MataraWeb, log: false do
    scope "/" do
      pipe_through :require_user_or_worker

      get "/:repo/info/refs", GitController, :refs
      post "/:repo/git-upload-pack", GitController, :upload
      post "/:repo/git-receive-pack", GitController, :receive_pack
    end

    match :*, "/*path", GitController, :not_found
  end

  scope "/rest/v1" do
    scope "/" do
      pipe_through :api

      get "/openapi.json", RenderSpec, []

      scope "/", V1, log: false do
        pipe_through :require_user

        get "/extensions", ExtensionController, :index
        put "/extensions/:identifier", ExtensionController, :update
        patch "/extensions/:identifier", ExtensionController, :set_enabled
        delete "/extensions/:identifier", ExtensionController, :delete
        get "/extensions/:identifier/storage", ExtensionController, :storage
        get "/revisions/:id/extension-references", RevisionController, :extension_references

        get "/users", UserController, :index
        post "/users", UserController, :create
        get "/users/:id", UserController, :show
        post "/tokens", TokenController, :create
        delete "/tokens/:id", TokenController, :delete

        get "/workbench-providers", WorkbenchProviderController, :index
        post "/workbench-providers", WorkbenchProviderController, :create
        get "/workbench-providers/:id", WorkbenchProviderController, :show
        patch "/workbench-providers/:id", WorkbenchProviderController, :update
        delete "/workbench-providers/:id", WorkbenchProviderController, :delete
        get "/workbench-providers/:id/tokens", WorkbenchProviderTokenController, :index
        post "/workbench-providers/:id/tokens", WorkbenchProviderTokenController, :create

        get "/floors", FloorController, :index
        post "/floors", FloorController, :create
        patch "/floors/:id", FloorController, :update
        delete "/floors/:id", FloorController, :delete
        get "/floors/:id/secrets", SecretController, :index
        put "/floors/:id/secrets/:name", SecretController, :update
        delete "/floors/:id/secrets/:name", SecretController, :delete
        get "/revisions/:id/secret-references", RevisionController, :secret_references
        get "/floors/:id/revisions", RevisionController, :index
        patch "/revisions/:id", RevisionController, :update
        post "/revisions/:id/fork", RevisionController, :fork
        get "/revisions/:id/station-groups", StationGroupController, :index
        post "/revisions/:id/station-groups", StationGroupController, :create
        patch "/station-groups/:id", StationGroupController, :update
        delete "/station-groups/:id", StationGroupController, :delete
        get "/revisions/:id/stations", StationController, :index
        post "/revisions/:id/stations", StationController, :create
        patch "/stations/:id", StationController, :update
        delete "/stations/:id", StationController, :delete

        get "/floors/:id/files", FileController, :index
        post "/floors/:id/files", FileController, :create
        get "/revisions/:id/skills", SkillController, :index
        post "/revisions/:id/skills", SkillController, :create
        delete "/revisions/:id/skills/:name", SkillController, :delete

        get "/orders", OrderController, :index
        post "/orders", OrderController, :create
        get "/orders/:id", OrderController, :show
        get "/orders/:id/items", ItemController, :index
        get "/items/:id", ItemController, :show
        get "/items/:id/children", ItemController, :children
        post "/items/:id/amend", ItemController, :amend
        post "/items/:id/accept", ItemController, :accept
        post "/items/:id/reject", ItemController, :reject
        post "/items/:id/cancel", ItemController, :cancel
        post "/items/:id/change-budget", ItemController, :change_budget
        post "/items/:id/retry", ItemController, :retry
        post "/items/:item_id/blockers/:id/clear", BlockerController, :clear
        get "/orders/:id/asks", AskController, :index
        put "/asks/:id/answer", AskController, :answer
        get "/orders/:id/history", OrderController, :history
      end
    end

    # Downloads and wake streams use their own response content types.
    scope "/", V1, log: false do
      pipe_through :require_user

      get "/floors/:id/files/:sha256", FileController, :show
      get "/revisions/:id/skills/:name", SkillController, :show
    end
  end

  scope "/worker/v1", MataraWeb.Worker.V1, log: false do
    pipe_through :require_worker

    get "/files/:sha256", FileController, :show
    post "/return_files", ReturnFileController, :create
    get "/returns/:child_id/:attempt/:position", ReturnFileController, :show
  end

  scope "/workbench-provider/v1", MataraWeb.WorkbenchProviderApi.V1, log: false do
    pipe_through :require_workbench_provider

    get "/socket", SocketController, :show
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:matara, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: MataraWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview

      live_session :svelte do
        live "/playground", MataraWeb.PlaygroundLive
      end
    end
  end

  scope "/ext", MataraWeb, log: false do
    pipe_through :extension_proxy

    match :*, "/:identifier/*rest", ExtensionProxyController, :forward
  end

  scope "/", MataraWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{MataraWeb.UserAuth, :require_authenticated}] do
      live "/floors", Floors.FloorLive.Index, :index
      live "/floors/:id", Floors.FloorLive.Show, :show
      live "/orders", Work.WorkOrderLive.Index, :index
      live "/orders/:id", Work.WorkOrderLive.Show, :show
      live "/settings", SettingsLive.Index, :index
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end

    get "/floors/:id/files/:sha256", Floors.FileController, :show
    get "/orders/:id/returns/:attempt/:position/download", Work.ReturnFileController, :download
    get "/orders/:id/returns/:attempt/:position/preview", Work.ReturnFileController, :preview
    post "/users/update-password", UserSessionController, :update_password
  end

  scope "/", MataraWeb do
    pipe_through :browser

    live_session :current_user,
      on_mount: [{MataraWeb.UserAuth, :mount_current_scope}] do
      live "/", HomeLive, :home
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end

  defp accept_rest_json(conn, _opts) do
    accepts(conn, ["json"])
  rescue
    Phoenix.NotAcceptableError ->
      conn |> Errors.not_acceptable() |> halt()
  end

  ## Authentication routes
end
