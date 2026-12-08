defmodule MataraWeb.Router do
  use MataraWeb, :router

  import MataraWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {MataraWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug OpenApiSpex.Plug.PutApiSpec, module: MataraWeb.Rest.ApiSpec
    plug :accept_rest_json
  end

  pipeline :rest_bearer do
    plug MataraWeb.Rest.BearerAuth
  end

  pipeline :rest_non_runtime do
    plug :exclude_runtime
  end

  scope "/", MataraWeb, log: false do
    pipe_through :rest_bearer

    match :*, "/mcp", CustomerMcp.Transport, []
    match :*, "/work_items/:id/mcp", WorkItemMcp.Transport, []
    match :*, "/work_items/:id/mcp/:name", WorkItemMcp.Forward, []
    match :*, "/work_items/:id/extensions/:identifier", Extension.Forward, []
    match :*, "/work_items/:id/extensions/:identifier/*suffix", Extension.Forward, []
  end

  scope "/work_orders/:id/git", MataraWeb, log: false do
    get "/:repo/info/refs", GitController, :refs
    post "/:repo/git-upload-pack", GitController, :upload
    post "/:repo/git-receive-pack", GitController, :receive_pack
    match :*, "/*path", GitController, :not_found
  end

  scope "/rest/v1" do
    scope "/" do
      pipe_through :api

      get "/openapi.json", OpenApiSpex.Plug.RenderSpec, []

      scope "/", MataraWeb.Rest, log: false do
        pipe_through :rest_bearer

        get "/floors", Controller, :list_floors
        get "/floors/:id/runs", Controller, :list_runs
        post "/floors/:id/heartbeat", Controller, :report_heartbeat
        post "/items/:id/runner-token", Controller, :mint_runner_token
        put "/items/:id/actual", Controller, :report_actual

        get "/extensions", Controller, :list_extensions
        put "/extensions/:identifier", Controller, :register_extension
        delete "/extensions/:identifier", Controller, :delete_extension
        get "/revisions/:id/extension-references", Controller, :list_extension_references

        scope "/" do
          pipe_through :rest_non_runtime

          get "/people", Controller, :list_people
          post "/people", Controller, :create_person
          get "/people/:id", Controller, :get_person
          post "/tokens", Controller, :issue_token
          delete "/tokens/:id", Controller, :revoke_token

          post "/floors", Controller, :create_floor
          patch "/floors/:id", Controller, :rename_floor
          delete "/floors/:id", Controller, :delete_floor
          get "/floors/:id/secrets", Controller, :list_secrets
          put "/floors/:id/secrets/:name", Controller, :set_secret
          delete "/floors/:id/secrets/:name", Controller, :delete_secret
          get "/revisions/:id/secret-references", Controller, :list_secret_references
          get "/floors/:id/revisions", Controller, :list_revisions
          patch "/revisions/:id", Controller, :update_revision
          post "/revisions/:id/fork", Controller, :fork_revision
          get "/revisions/:id/groups", Controller, :list_groups
          post "/revisions/:id/groups", Controller, :create_group
          patch "/groups/:id", Controller, :update_group
          delete "/groups/:id", Controller, :delete_group
          get "/revisions/:id/stations", Controller, :list_stations
          post "/revisions/:id/stations", Controller, :create_station
          get "/stations/:id/setup", Controller, :station_setup
          patch "/stations/:id", Controller, :update_station
          delete "/stations/:id", Controller, :delete_station

          get "/floors/:id/files", FilesController, :list_files
          post "/floors/:id/files", FilesController, :put_file
          get "/revisions/:id/skills", FilesController, :list_skills
          post "/revisions/:id/skills", FilesController, :put_skill
          delete "/revisions/:id/skills/:name", FilesController, :delete_skill

          get "/orders", Controller, :list_orders
          post "/orders", Controller, :submit_order
          get "/orders/:id", Controller, :get_order
          get "/orders/:id/items", Controller, :list_items
          get "/items/:id", Controller, :get_item
          get "/items/:id/agent", Controller, :agent_view
          post "/items/:id/inbox", Controller, :read_inbox
          put "/items/:id/heartbeat", Controller, :runner_heartbeat
          put "/items/:id/parked", Controller, :park_runner
          post "/items/:id/transcript", Controller, :append_transcript
          get "/items/:id/children", Controller, :list_children
          post "/items/:id/children", Controller, :create_child
          post "/items/:id/actions/:action", Controller, :act
          put "/items/:id/session", Controller, :report_session
          post "/items/:id/spend", Controller, :report_spend
          get "/orders/:id/asks", Controller, :list_asks
          put "/asks/:id/answer", Controller, :answer_ask
          get "/orders/:id/history", Controller, :list_events

          get "/approval-requests", Controller, :list_approval_requests
          get "/approval-requests/:id", Controller, :get_approval_request
          put "/approval-requests/:id/answer", Controller, :answer_approval_request
          get "/items/:item_id/approval-session", Controller, :get_approval_session
          put "/items/:item_id/approval-session", Controller, :claim_approval_session
          delete "/items/:item_id/approval-session", Controller, :release_approval_session

          put "/items/:item_id/approval-diagnostics/:request_id",
              Controller,
              :record_approval_diagnostic

          post "/items/:item_id/approval-requests", Controller, :raise_approval_request
          get "/items/:item_id/approval-requests/:id", Controller, :get_runner_approval_request
          put "/items/:item_id/approval-requests/:id/close", Controller, :close_approval_request
        end
      end
    end

    # Downloads and wake streams use their own response content types.
    scope "/", MataraWeb.Rest, log: false do
      pipe_through [:rest_bearer, :rest_non_runtime]

      get "/items/:id/attachments/:sha256", FilesController, :download_input
      get "/floors/:id/files/:sha256", FilesController, :download_file
      get "/revisions/:id/skills/:name", FilesController, :download_skill
      get "/items/:id/transcript", Controller, :read_transcript
      get "/items/:id/wake", WakeController, :wake
    end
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
    end
  end

  if Application.compile_env(:matara, :dev_routes) || Application.compile_env(:matara, :dev_pages) do
    scope "/dev" do
      pipe_through :browser

      live "/work-orders/:id", MataraWeb.Work.WorkOrderLive, :show
    end
  end

  ## Authentication routes

  scope "/", MataraWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{MataraWeb.UserAuth, :require_authenticated}, MataraWeb.NeedsYouCount] do
      live "/floors", FloorsLive, :index
      live "/orders", OrdersLive, :index
      live "/orders/:id", OrderLive, :show
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
    end

    get "/floors/:id/files/:sha256", Rest.FilesController, :browser_download
    get "/items/:id/transcript", Rest.Controller, :browser_transcript
    post "/users/update-password", UserSessionController, :update_password
  end

  scope "/", MataraWeb do
    pipe_through :browser

    live_session :current_user,
      on_mount: [{MataraWeb.UserAuth, :mount_current_scope}, MataraWeb.NeedsYouCount] do
      live "/", HomeLive, :home
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end

  defp exclude_runtime(%{assigns: %{current_scope: %{kind: :runtime}}} = conn, _opts),
    do: conn |> MataraWeb.Rest.Errors.context(:not_found) |> halt()

  defp exclude_runtime(conn, _opts), do: conn

  defp accept_rest_json(conn, _opts) do
    accepts(conn, ["json"])
  rescue
    Phoenix.NotAcceptableError ->
      conn |> MataraWeb.Rest.Errors.not_acceptable() |> halt()
  end
end
