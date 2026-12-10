defmodule MataraWeb.FloorLiveTest do
  use MataraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Extensions
  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Views
  alias Matara.WorkProjections

  @moduletag :tmp_dir

  setup %{conn: conn, tmp_dir: dir} do
    previous = System.get_env("MATARA_FILES_DIR")
    System.put_env("MATARA_FILES_DIR", Path.join(dir, "data"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_FILES_DIR", previous),
        else: System.delete_env("MATARA_FILES_DIR")
    end)

    owner = AcceptanceFixtures.user(:owner)
    scope = Accounts.scope_for_user(owner)
    projections = WorkProjections.start()

    %{conn: log_in_user(conn, owner), scope: scope, dir: dir, projections: projections}
  end

  describe "the summary" do
    test "shows the name, the default Revision and the counts", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      assert has_element?(view, "#floor-summary h1", "Product")
      assert has_element?(view, "#floor-default-revision", "Default Revision 2")
      assert has_element?(view, "#floor-revisions-count", "2")
      assert has_element?(view, "#floor-stations-count", "3")
      assert has_element?(view, "#floor-open-work-orders", "1")
    end

    test "updates when a Work Order ends", ctx do
      floor = floor_with_two_revisions(ctx)
      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      assert has_element?(view, "#floor-open-work-orders", "1")

      assert {:ok, _} = Work.act(ctx.scope, floor.root_item_id, "cancel", %{})
      WorkProjections.settle(ctx.projections)
      assert has_element?(view, "#floor-open-work-orders", "0")
    end
  end

  describe "the Revision switch" do
    test "lists the Revisions and marks the default and the frozen ones", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      assert tab_labels(view) == ["Editable2Default", "Frozen1"]
      assert selected_tab(view) =~ "2"
    end

    test "shows the default Revision when the address names none", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      assert has_element?(view, "#floor-revision-title", "Revision 2")
      assert has_element?(view, "#floor-revision-state", "Editable")
    end

    test "shows the Revision named in the address and follows a click on a tab", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")
      assert has_element?(view, "#floor-revision-title", "Revision 1")
      assert has_element?(view, "#floor-revision-state", "Frozen")
      assert selected_tab(view) =~ "1"

      view |> element("#floor-revision-switch a", "2") |> render_click()
      assert_patch(view, ~p"/floors/#{floor.id}?revision=2")
      assert has_element?(view, "#floor-revision-title", "Revision 2")
      assert selected_tab(view) =~ "2"
    end

    test "loads only the chosen Revision", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")
      assert has_element?(view, "#floor-shape", "Team Lead")
      refute has_element?(view, "#floor-shape", "extra")

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=2")
      assert has_element?(view, "#floor-shape", "extra")
    end

    test "answers not found for an unknown Revision", ctx do
      floor = floor_with_two_revisions(ctx)
      other = floor(ctx.scope, "Other")

      for revision <- ["3", "0", "-1", "abc", "1.5", ""] do
        assert_error_sent 404, fn ->
          get(ctx.conn, ~p"/floors/#{floor.id}?revision=#{revision}")
        end
      end

      assert {:ok, _} = Revisions.fork_revision(ctx.scope, other.default_revision_id)

      assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{floor.id}?revision=3") end
    end

    test "keeps the chosen Revision in the list beyond the newest ones, and loads older ones",
         ctx do
      floor = floor(ctx.scope, "Many")

      Enum.reduce(1..24, floor.default_revision_id, fn _n, revision_id ->
        assert {:ok, fork} = Revisions.fork_revision(ctx.scope, revision_id)
        fork.id
      end)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=2")
      labels = tab_labels(view)
      assert length(labels) == 21
      assert List.last(labels) == "Editable2"
      assert has_element?(view, "#floor-more-revisions", "Show older Revisions")

      view |> element("#floor-more-revisions") |> render_click()
      assert length(tab_labels(view)) == 25
      refute has_element?(view, "#floor-more-revisions")
    end
  end

  describe "the contents of a Revision" do
    test "are sections of one card whose header names the Revision and its marks", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")
      assert has_element?(view, "#floor-revision header h2", "Revision 1")
      assert has_element?(view, "#floor-revision header > div", "Frozen")
      refute has_element?(view, "#floor-revision header > div", "Default")
      assert has_element?(view, "#floor-revision-picker")

      for section <- ~w(settings shape skills references) do
        assert has_element?(view, "#floor-revision section#floor-#{section}")
      end

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      assert has_element?(view, "#floor-revision header > div", "Default")
      refute has_element?(view, "#floor-revision header > div", "Frozen")
    end

    test "shows the settings", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")
      assert has_element?(view, "#floor-handoff-rounds", "7")
      assert has_element?(view, "#floor-runtime", "docker.image")
      assert has_element?(view, "#floor-runtime", "example/station:1")
      assert has_element?(view, "#floor-load-on-start", "playbook")
    end

    test "shows the Skills", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")
      assert has_element?(view, "#floor-skills", "playbook")
    end

    test "shows the secret and Extension references and whether they are set", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")
      assert has_element?(view, "#floor-secret-references", "crm-token")
      assert has_element?(view, "#floor-secret-references", "used by lead")
      assert has_element?(view, "#floor-secret-references", "Set")
      assert has_element?(view, "#floor-extension-references", "com.example.tickets")
      assert has_element?(view, "#floor-extension-references", "Registered")
      refute has_element?(view, "#floor-extension-references", "com.example.absent")

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=2")
      assert has_element?(view, "#floor-secret-references", "missing-token")
      assert has_element?(view, "#floor-secret-references", "used by extra")
      assert has_element?(view, "#floor-secret-references", "Not set")
      assert has_element?(view, "#floor-extension-references", "com.example.absent")
      assert has_element?(view, "#floor-extension-references", "Not registered")
    end

    test "does not show prompts, setup scripts, MCP server details or secret values", ctx do
      floor = floor_with_two_revisions(ctx)

      assert {:ok, _view, html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")

      for hidden <- ["Never show this prompt", "echo never-show-setup", "crm.example", "s3cr3t"] do
        refute html =~ hidden
      end
    end

    test "says so when a Revision holds nothing", ctx do
      floor = floor(ctx.scope, "Bare")

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      assert has_element?(view, "#floor-stations-none")
      assert has_element?(view, "#floor-skills", "no Skills")
      assert has_element?(view, "#floor-references", "no secrets and no Extensions")
      assert has_element?(view, "#floor-runtime-none")
      assert has_element?(view, "#floor-load-on-start-none")
      refute has_element?(view, "#floor-shape a")
    end

    test "updates when the Floor or its Revisions change", ctx do
      floor = floor_with_two_revisions(ctx)
      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      refute has_element?(view, "#floor-shape", "late")

      station(ctx.scope, floor.default_revision_id, "late")
      assert has_element?(view, "#floor-shape", "late")
      assert has_element?(view, "#floor-stations-count", "4")

      assert {:ok, fork} = Revisions.fork_revision(ctx.scope, floor.default_revision_id)
      assert has_element?(view, "#floor-revisions-count", "3")
      assert view |> tab_labels() |> hd() == "Editable3"
      assert fork.number == 3

      assert {:ok, _} = ByID.rename_floor(ctx.scope, floor.id, %{"name" => "Renamed"})
      assert has_element?(view, "#floor-summary h1", "Renamed")
    end
  end

  describe "the shape of a Revision" do
    test "draws each root with what it sends to, a box for each group below the top", ctx do
      floor = floor(ctx.scope, "Nested")
      revision_id = floor.default_revision_id
      assert {:ok, %{data: [top]}} = Revisions.list_groups(ctx.scope, revision_id, %{})

      lead = titled_station(ctx.scope, revision_id, top.id, "lead", "Team Lead")
      research = titled_station(ctx.scope, revision_id, top.id, "research", nil)
      build = group(ctx.scope, revision_id, "build", top.id)
      builder = titled_station(ctx.scope, revision_id, build.id, "builder", "Builder")
      release = group(ctx.scope, revision_id, "release", build.id)
      packager = titled_station(ctx.scope, revision_id, release.id, "packager", nil)
      docs = group(ctx.scope, revision_id, "docs", top.id)

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")

      sends = ~s(#floor-shape ul[aria-label="Team Lead sends to"] > li >)
      assert has_element?(view, "#floor-shape-station-#{lead.id}", "Team Lead")
      refute has_element?(view, "#floor-shape li #floor-shape-station-#{lead.id}")
      assert has_element?(view, "#{sends} div > #floor-shape-station-#{research.id}", "research")
      assert has_element?(view, "#{sends} #floor-shape-group-#{build.id}", "build")
      refute has_element?(view, "#floor-shape-group-#{top.id}")
      refute has_element?(view, "#floor-shape", top.name)

      assert has_element?(
               view,
               ~s(#floor-shape-group-#{build.id} ul[aria-label="Builder sends to"] > li > #floor-shape-group-#{release.id})
             )

      assert has_element?(
               view,
               "#floor-shape-group-#{build.id} #floor-shape-station-#{builder.id}"
             )

      assert has_element?(
               view,
               "#floor-shape-group-#{release.id} #floor-shape-station-#{packager.id}",
               "packager"
             )

      assert has_element?(view, "#floor-shape-group-#{docs.id}", "docs")
      refute has_element?(view, "#{sends} #floor-shape-group-#{docs.id}")
    end

    test "shows the Stations of a group whose root is not set, without lines", ctx do
      floor = floor(ctx.scope, "Unrooted")
      revision_id = floor.default_revision_id
      assert {:ok, %{data: [top]}} = Revisions.list_groups(ctx.scope, revision_id, %{})
      lead = titled_station(ctx.scope, revision_id, top.id, "lead", nil)
      other = titled_station(ctx.scope, revision_id, top.id, "other", nil)

      Matara.Revisions.StationGroup
      |> Repo.get!(top.id)
      |> Ecto.Changeset.change(root_station_id: nil)
      |> Repo.update!()

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      assert has_element?(view, "#floor-shape li #floor-shape-station-#{lead.id}")
      assert has_element?(view, "#floor-shape li #floor-shape-station-#{other.id}")
      refute has_element?(view, ~s(#floor-shape ul[aria-label$="sends to"]))
    end
  end

  describe "the Station drawer" do
    test "opens from a tile, switches to another Station and closes", ctx do
      floor = floor_with_two_revisions(ctx)
      lead = station_id(floor, 1, "lead")
      reviewer = station_id(floor, 1, "reviewer")

      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}?revision=1")
      refute has_element?(view, "#floor-station-drawer")

      view |> element("#floor-shape-station-#{lead}") |> render_click()
      assert_patch(view, ~p"/floors/#{floor.id}?revision=1&station=#{lead}")
      assert has_element?(view, "#floor-station-drawer-name", "Team Lead")
      assert has_element?(view, "#floor-station-drawer", "lead")
      assert has_element?(view, "#floor-station-drawer", "Root of its group")
      assert has_element?(view, "#floor-station-drawer-job", "Plan the delivery.")
      assert has_element?(view, "#floor-station-drawer-profiles", "gpt-6.2-sol")
      assert has_element?(view, "#floor-station-drawer-profiles", "codex")
      assert has_element?(view, "#floor-station-drawer-skills", "playbook")
      assert has_element?(view, ~s(#floor-shape-station-#{lead}[aria-current="true"]))

      view |> element("#floor-shape-station-#{reviewer}") |> render_click()
      assert_patch(view, ~p"/floors/#{floor.id}?revision=1&station=#{reviewer}")
      assert has_element?(view, "#floor-station-drawer-name", "reviewer")
      assert has_element?(view, "#floor-station-drawer-group", "review")
      refute has_element?(view, "#floor-station-drawer-job")
      refute has_element?(view, ~s(#floor-shape-station-#{lead}[aria-current="true"]))

      view |> element(~s(#floor-station-drawer button[aria-label="Close menu"])) |> render_click()
      assert_patch(view, ~p"/floors/#{floor.id}?revision=1")
      refute has_element?(view, "#floor-station-drawer")
    end

    test "opens from the address, and answers not found for an unknown Station", ctx do
      floor = floor_with_two_revisions(ctx)
      lead = station_id(floor, 1, "lead")

      assert {:ok, view, _html} =
               live(ctx.conn, ~p"/floors/#{floor.id}?revision=1&station=#{lead}")

      assert has_element?(view, "#floor-station-drawer-name", "Team Lead")

      for station <- [Ecto.UUID.generate(), "abc", "", lead] do
        assert_error_sent 404, fn ->
          get(ctx.conn, ~p"/floors/#{floor.id}?revision=2&station=#{station}")
        end
      end
    end
  end

  describe "editing" do
    test "opens with the name and the default Revision, and closes", ctx do
      floor = floor_with_two_revisions(ctx)
      assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      refute has_element?(view, "#floor-edit")

      view |> element("#floor-edit-button") |> render_click()
      assert has_element?(view, ~s(#floor-edit-name[value="Product"]))
      assert has_element?(view, "#floor-edit-revision option[selected]", "Revision 2")
      assert has_element?(view, "#floor-edit-revision option", "Revision 1 (frozen)")
      refute has_element?(view, "#floor-edit-revision option", "false")

      render_click(view, "close_edit")
      refute has_element?(view, "#floor-edit")
    end

    test "saves the name and the default Revision", ctx do
      floor = floor_with_two_revisions(ctx)
      view = open_edit(ctx, floor)

      assert {:ok, %{data: revisions}} = Revisions.list_revisions(system(), floor.id, %{})
      first = Enum.find(revisions, &(&1.number == 1))

      save(view, %{"name" => "Renamed", "default_revision_id" => first.id})

      refute has_element?(view, "#floor-edit")
      assert has_element?(view, "#floor-summary h1", "Renamed")
      assert has_element?(view, "#floor-default-revision", "Default Revision 1")
    end

    test "renames a Floor whose default Revision has no Stations", ctx do
      floor = floor(ctx.scope, "Bare")
      view = open_edit(ctx, floor)

      save(view, %{"name" => "Still bare"})

      refute has_element?(view, "#floor-edit")
      assert has_element?(view, "#floor-summary h1", "Still bare")
    end

    test "shows what is wrong with the name", ctx do
      floor(ctx.scope, "Taken")
      floor = floor(ctx.scope, "Mine")
      view = open_edit(ctx, floor)

      save(view, %{"name" => ""})
      assert has_element?(view, "#floor-edit", "can't be blank")

      save(view, %{"name" => "Taken"})
      assert has_element?(view, "#floor-edit", "has already been taken")

      save(view, %{"name" => String.duplicate("a", 201)})
      assert has_element?(view, "#floor-edit", "must be at most 200 characters")
      assert has_element?(view, "#floor-summary h1", "Mine")
    end

    test "says why a Revision cannot be the default", ctx do
      floor = floor(ctx.scope, "Bare")
      assert {:ok, _} = Revisions.fork_revision(ctx.scope, floor.default_revision_id)
      view = open_edit(ctx, floor)

      assert {:ok, %{data: revisions}} = Revisions.list_revisions(system(), floor.id, %{})
      second = Enum.find(revisions, &(&1.number == 2))

      save(view, %{"name" => "Bare", "default_revision_id" => second.id})

      assert has_element?(view, "#floor-edit", "Revision 2 cannot be the default")
      assert has_element?(view, "#floor-default-revision", "Default Revision 1")
    end

    test "is not offered to a member, and is refused if they ask anyway", ctx do
      floor = floor(ctx.scope, "Guarded")
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:member))
      assert {:ok, view, _html} = live(conn, ~p"/floors/#{floor.id}")
      refute has_element?(view, "#floor-edit-button")

      render_click(view, "open_edit")
      save(view, %{"name" => "Mine now"})

      assert has_element?(view, "#floor-edit-error", "Only an Owner or an admin")
      assert has_element?(view, "#floor-summary h1", "Guarded")
    end
  end

  describe "deleting" do
    test "asks first, then deletes and goes to the Floors list", ctx do
      floor = floor(ctx.scope, "Doomed")
      view = open_edit(ctx, floor)

      view |> element("#floor-delete") |> render_click()
      assert has_element?(view, "#floor-delete-confirm", "Doomed")

      view |> element("#floor-delete-no") |> render_click()
      refute has_element?(view, "#floor-delete-confirm")
      assert has_element?(view, "#floor-edit-form")

      view |> element("#floor-delete") |> render_click()
      view |> element("#floor-delete-yes") |> render_click()

      assert_redirect(view, ~p"/floors")
      assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(ctx.scope, floor.id) end
    end

    test "says that a Floor with Work Orders cannot be deleted", ctx do
      floor = floor_with_two_revisions(ctx)
      view = open_edit(ctx, floor)

      view |> element("#floor-delete") |> render_click()
      view |> element("#floor-delete-yes") |> render_click()

      assert has_element?(view, "#floor-edit-error", "This Floor has Work Orders")
      assert Floors.get_floor!(ctx.scope, floor.id)
    end
  end

  test "the Floor page answers not found for an unknown or deleted Floor", ctx do
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{Ecto.UUID.generate()}") end
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/not-a-floor") end

    floor = floor(ctx.scope, "Gone")
    assert {:ok, _} = ByID.mark_floor_deleted(ctx.scope, floor.id)
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{floor.id}") end
  end

  defp open_edit(ctx, floor) do
    assert {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
    view |> element("#floor-edit-button") |> render_click()
    view
  end

  defp save(view, params),
    do: view |> element("#floor-edit-form") |> render_submit(%{"floor" => params})

  defp tab_labels(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#floor-revision-switch a")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.split() |> Enum.join(" ")))
  end

  defp selected_tab(view) do
    view
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query(~s(#floor-revision-switch a[aria-current="page"]))
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp floor(scope, name) do
    assert {:ok, floor} = CrossContext.create_floor(scope, %{"name" => name})
    floor
  end

  defp floor_with_two_revisions(ctx) do
    scope = ctx.scope
    floor = floor(scope, "Product")
    revision_id = floor.default_revision_id

    assert {:ok, %{data: [top | _]}} = Revisions.list_groups(scope, revision_id, %{})

    assert {:ok, review} =
             ByID.create_group(scope, revision_id, %{
               "name" => "review",
               "parent_group_id" => top.id
             })

    assert {:ok, revision} =
             ByID.update_revision(scope, revision_id, %{
               "handoff_rounds" => 7,
               "runtime" => %{"docker" => %{"image" => "example/station:1"}},
               "load_on_start" => ["playbook"]
             })

    assert revision.handoff_rounds == 7

    assert {:ok, _} = ByID.put_skill(scope, revision_id, "playbook", skill_upload(ctx.dir))

    assert {:ok, lead} =
             ByID.create_station(
               scope,
               revision_id,
               station_attrs(top.id, "lead", %{
                 "title" => "Team Lead",
                 "job" => "Plan the delivery.",
                 "prompt" => "Never show this prompt",
                 "setup" => "echo never-show-setup",
                 "skills" => ["playbook"],
                 "extensions" => %{"com.example.tickets" => %{}},
                 "mcp_servers" => [
                   %{
                     "name" => "crm",
                     "url" => "http://crm.example/mcp",
                     "headers" => %{
                       "Authorization" => %{"secret" => "crm-token"}
                     }
                   }
                 ]
               })
             )

    assert {:ok, reviewer} =
             ByID.create_station(scope, revision_id, station_attrs(review.id, "reviewer"))

    assert {:ok, _} = ByID.update_group(scope, top.id, %{"root_station_id" => lead.id})

    assert {:ok, _} =
             ByID.update_group(scope, review.id, %{"root_station_id" => reviewer.id})

    assert {:ok, _} = Floors.set_secret(scope, floor.id, "crm-token", "s3cr3t")

    assert {:ok, _} =
             Extensions.register(scope, "com.example.tickets", %{
               "address" => "https://tickets.example/api"
             })

    root_item_id = submit(scope, floor, "Freeze the first Revision")
    assert {:ok, fork} = Revisions.fork_revision(scope, revision_id)
    assert {:ok, %{data: [group | _]}} = Revisions.list_groups(scope, fork.id, %{})

    assert {:ok, _} =
             ByID.create_station(
               scope,
               fork.id,
               station_attrs(group.id, "extra", %{
                 "extensions" => %{"com.example.absent" => %{}},
                 "mcp_servers" => [
                   %{
                     "name" => "other",
                     "url" => "http://other.example/mcp",
                     "headers" => %{"Authorization" => %{"secret" => "missing-token"}}
                   }
                 ]
               })
             )

    assert {:ok, _} =
             ByID.rename_floor(scope, floor.id, %{"default_revision_id" => fork.id})

    floor |> Map.put(:default_revision_id, fork.id) |> Map.put(:root_item_id, root_item_id)
  end

  defp station_id(floor, number, name) do
    assert {:ok, %{data: revisions}} = Revisions.list_revisions(system(), floor.id, %{})
    revision = Enum.find(revisions, &(&1.number == number))
    assert {:ok, %{data: stations}} = Revisions.list_stations(system(), revision.id, %{})
    Enum.find(stations, &(&1.name == name)).id
  end

  defp system, do: Matara.Access.Scope.system()

  defp station(scope, revision_id, name) do
    assert {:ok, %{data: [group | _]}} = Revisions.list_groups(scope, revision_id, %{})

    assert {:ok, station} =
             ByID.create_station(scope, revision_id, station_attrs(group.id, name))

    station
  end

  defp group(scope, revision_id, name, parent_id) do
    assert {:ok, group} =
             ByID.create_group(scope, revision_id, %{
               "name" => name,
               "parent_group_id" => parent_id
             })

    group
  end

  defp titled_station(scope, revision_id, group_id, name, title) do
    assert {:ok, station} =
             ByID.create_station(
               scope,
               revision_id,
               station_attrs(group_id, name, %{"title" => title})
             )

    station
  end

  defp station_attrs(group_id, name, extra \\ %{}) do
    Map.merge(
      %{
        "group_id" => group_id,
        "name" => name,
        "profiles" => [
          %{
            "name" => "default",
            "harness" => "codex",
            "model" => "gpt-6.2-sol",
            "when" => "Default",
            "recommended" => true
          }
        ]
      },
      extra
    )
  end

  defp skill_upload(dir) do
    path = Path.join(dir, "playbook.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# playbook\n"}], [:compressed])

    %Plug.Upload{path: path, filename: "playbook.tar.gz", content_type: "application/gzip"}
  end

  defp submit(scope, floor, title) do
    assert {:ok, work_order} =
             Work.submit_work_order(scope, %{
               "floor_id" => floor.id,
               "title" => title,
               "request" => "Deliver it",
               "budget_nano" => 40_000_000_000
             })

    to_string(Repo.get!(Views.WorkItem, work_order.root_work_item_id).id)
  end
end
