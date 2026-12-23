defmodule MataraWeb.Floors.FloorLive.ShowTest do
  use MataraWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Matara.WorkOrderPageFixtures
  import Phoenix.LiveViewTest

  alias Matara.AcceptanceFixtures
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Ids
  alias Matara.Repo
  alias Matara.Revisions

  setup %{conn: conn} do
    ctx = floor_with_stations()
    Map.put(ctx, :conn, log_in_user(conn, ctx.owner))
  end

  test "shows the name, the default Revision and the counts", ctx do
    submit(ctx)
    settle(ctx)
    view = open(ctx)
    name = ctx.floor.name

    assert %{
             "name" => ^name,
             "defaultRevision" => 1,
             "revisions" => 1,
             "stations" => 2,
             "open" => 1,
             "editable" => true,
             "floorsHref" => "/floors"
           } = shown(view)
  end

  test "keeps the Revision named in the address", ctx do
    {:ok, _} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)
    {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{ctx.floor.id}?revision=2")

    assert shown(view)["defaultRevision"] == 1
    assert revision(view)["number"] == 2

    render_patch(view, ~p"/floors/#{ctx.floor.id}")
    assert revision(view)["number"] == 1
  end

  describe "the Revision picker" do
    test "lists the Revisions, newest first, and marks the default and the frozen ones", ctx do
      submit(ctx)
      settle(ctx)
      {:ok, _} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)
      view = open(ctx)

      assert %{"number" => 1, "isDefault" => true, "frozen" => true, "more" => false} =
               revision(view)

      assert [
               %{"number" => 2, "isDefault" => false, "frozen" => false, "current" => false},
               %{"number" => 1, "isDefault" => true, "frozen" => true, "current" => true} = one
             ] = revision(view)["choices"]

      assert one["href"] == "/floors/#{ctx.floor.id}?revision=1"
    end

    test "switching shows the chosen Revision's shape", ctx do
      {:ok, fork} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)
      station(ctx, fork.id, top_group(ctx, fork.id), "extra")
      view = open(ctx)
      refute "extra" in station_labels(view)

      [%{"href" => href} | _] = revision(view)["choices"]
      render_patch(view, href)

      assert revision(view)["number"] == 2
      assert "extra" in station_labels(view)
    end

    test "keeps the chosen Revision when a new one arrives", ctx do
      {:ok, _} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)
      {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{ctx.floor.id}?revision=1")

      {:ok, _} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)

      assert numbers(view) == [3, 2, 1]
      assert revision(view)["number"] == 1

      assert [%{"number" => 1}] = Enum.filter(revision(view)["choices"], & &1["current"])
    end

    test "keeps the chosen Revision beyond the newest ones, and loads older ones", ctx do
      Enum.reduce(1..24, ctx.floor.default_revision_id, fn _n, revision_id ->
        {:ok, fork} = Revisions.fork_revision(ctx.customer, revision_id)
        fork.id
      end)

      {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{ctx.floor.id}?revision=2")
      assert revision(view)["more"]
      assert 2 in numbers(view)
      refute 3 in numbers(view)

      render_hook(view, "more_revisions", %{})

      refute revision(view)["more"]
      assert numbers(view) == Enum.to_list(25..1//-1)
    end
  end

  describe "the shape" do
    test "has each root with what it sends to, and a group for each one below the top", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Nested"})
      ctx = %{ctx | floor: floor}
      id = floor.default_revision_id
      top = top_group(ctx, id)
      lead = station(ctx, id, top, "lead", %{"title" => "Team Lead"})
      research = station(ctx, id, top, "research")
      build = group(ctx, id, "build", top)
      builder = station(ctx, id, build.id, "builder", %{"title" => "Builder"})
      release = group(ctx, id, "release", build.id)
      packager = station(ctx, id, release.id, "packager")
      docs = group(ctx, id, "docs", top)
      view = open(ctx)

      shape = revision(view)["shape"]
      assert %{"label" => "Team Lead", "href" => href} = shape["root"]
      assert href == "/floors/#{floor.id}?station=#{lead.id}"
      assert shape["loose"] == [shape_group(shape["loose"], docs.id)]

      assert [%{"station" => %{"id" => research_id, "label" => "research"}}, %{"group" => built}] =
               shape["sends"]

      assert research_id == research.id
      assert %{"name" => "build", "root" => %{"id" => builder_id}, "loose" => []} = built
      assert builder_id == builder.id

      assert [%{"group" => %{"name" => "release", "root" => %{"id" => packager_id}}}] =
               built["sends"]

      assert packager_id == packager.id
    end

    test "links each Station to this page with it opened in the same Revision", ctx do
      {:ok, _} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)
      {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{ctx.floor.id}?revision=2")

      %{"root" => %{"id" => id, "href" => href}} = revision(view)["shape"]

      assert href == "/floors/#{ctx.floor.id}?revision=2&station=#{id}"
    end

    test "has no lines in a group whose root is not set", ctx do
      top = top_group(ctx, ctx.floor.default_revision_id)

      Matara.Revisions.StationGroup
      |> Repo.get!(top)
      |> Ecto.Changeset.change(root_station_id: nil)
      |> Repo.update!()

      assert %{"root" => nil, "sends" => [], "loose" => [_, _]} =
               revision(open(ctx))["shape"]
    end

    test "is absent when the Revision has no Stations", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Bare"})

      assert revision(open(%{ctx | floor: floor}))["shape"] == nil
    end

    test "follows the Stations live", ctx do
      view = open(ctx)

      id = ctx.floor.default_revision_id
      station(ctx, id, group(ctx, id, "late", top_group(ctx, id)).id, "latecomer")

      assert "latecomer" in station_labels(view)
    end
  end

  describe "the contents of a Revision" do
    @describetag :tmp_dir

    test "has its settings, Skills and references, and nothing secret", ctx do
      id = ctx.floor.default_revision_id
      top = top_group(ctx, id)

      {:ok, _} =
        ByID.update_revision(ctx.customer, id, %{
          "handoff_rounds" => 7,
          "runtime" => %{"docker" => %{"image" => "example/station:1"}},
          "load_on_start" => ["playbook"]
        })

      {:ok, _} = ByID.put_skill(ctx.customer, id, "playbook", skill_upload(ctx.tmp_dir))

      station(ctx, id, top, "lead", %{
        "setup" => "echo never-show-setup",
        "extensions" => %{"com.example.tickets" => %{}},
        "mcp_servers" => [
          %{
            "name" => "crm",
            "url" => "http://crm.example/mcp",
            "headers" => %{"Authorization" => %{"secret" => "crm-token"}}
          }
        ]
      })

      view = open(ctx)

      assert %{
               "settings" => %{
                 "handoffRounds" => 7,
                 "runtime" => [%{"key" => "docker.image", "value" => "example/station:1"}],
                 "loadOnStart" => ["playbook"]
               },
               "skills" => ["playbook"],
               "secrets" => [%{"name" => "crm-token", "stations" => ["lead"], "set" => false}],
               "extensions" => [
                 %{"identifier" => "com.example.tickets", "registered" => false}
               ]
             } = revision(view)

      {:ok, _} = Floors.set_secret(ctx.customer, ctx.floor.id, "crm-token", "s3cr3t")
      render_patch(view, ~p"/floors/#{ctx.floor.id}")
      assert [%{"set" => true}] = revision(view)["secrets"]

      for hidden <- ["echo never-show-setup", "crm.example", "s3cr3t"] do
        refute inspect(props(view), limit: :infinity, printable_limit: :infinity) =~ hidden
      end
    end

    test "is empty in every part for a Revision with nothing set", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Bare"})

      assert %{
               "settings" => %{"runtime" => [], "loadOnStart" => []},
               "skills" => [],
               "secrets" => [],
               "extensions" => []
             } = revision(open(%{ctx | floor: floor}))
    end
  end

  describe "an opened Station" do
    test "is named in the address, with its details, and closes", ctx do
      id = ctx.floor.default_revision_id
      top = top_group(ctx, id)

      lead =
        station(ctx, id, top, "lead", %{
          "title" => "Team Lead",
          "job" => "Plan the delivery.\nThen check it.",
          "prompt" => "Never show this prompt",
          "profiles" => [
            %{
              "name" => "default",
              "harness" => "codex",
              "model" => "gpt-6.2-sol",
              "when" => "Default",
              "recommended" => true
            }
          ]
        })

      view = open(ctx)
      assert opened(view) == nil

      render_patch(view, ~p"/floors/#{ctx.floor.id}?station=#{lead.id}")

      assert %{
               "name" => "lead",
               "title" => "Team Lead",
               "job" => "Plan the delivery.\nThen check it.",
               "root" => false,
               "skills" => [],
               "profiles" => [profile]
             } = opened(view)

      assert profile == %{"name" => "default", "harness" => "codex", "model" => "gpt-6.2-sol"}
      refute inspect(props(view)) =~ "Never show this prompt"

      render_hook(view, "close_station", %{})

      assert_patch(view, ~p"/floors/#{ctx.floor.id}")
      assert opened(view) == nil
    end

    test "opens from the address, and keeps the Revision when it closes", ctx do
      {:ok, fork} = Revisions.fork_revision(ctx.customer, ctx.floor.default_revision_id)
      station = station(ctx, fork.id, top_group(ctx, fork.id), "extra")

      {:ok, view, _html} =
        live(ctx.conn, ~p"/floors/#{ctx.floor.id}?revision=2&station=#{station.id}")

      assert opened(view)["name"] == "extra"

      render_hook(view, "close_station", %{})
      assert_patch(view, ~p"/floors/#{ctx.floor.id}?revision=2")

      for unknown <- [Ecto.UUID.generate(), "abc", ""] do
        assert_error_sent 404, fn ->
          get(ctx.conn, ~p"/floors/#{ctx.floor.id}?station=#{unknown}")
        end
      end

      assert_error_sent 404, fn ->
        get(ctx.conn, ~p"/floors/#{ctx.floor.id}?station=#{station.id}")
      end
    end

    test "follows the Station live and closes when it is deleted", ctx do
      id = ctx.floor.default_revision_id
      added = station(ctx, id, top_group(ctx, id), "temporary")

      {:ok, view, _html} =
        live(ctx.conn, ~p"/floors/#{ctx.floor.id}?station=#{added.id}")

      {:ok, _} = ByID.update_station(ctx.customer, added.id, %{"title" => "Renamed"})
      assert opened(view)["title"] == "Renamed"

      {:ok, _} = ByID.delete_station(ctx.customer, added.id)
      assert opened(view) == nil
    end
  end

  test "answers not found for an unknown Revision or Floor", ctx do
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{ctx.floor.id}?revision=9") end
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{ctx.floor.id}?revision=x") end
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{Ids.new_floor_id()}") end
  end

  test "answers a bad request for a malformed Floor id", ctx do
    assert_error_sent 400, fn -> get(ctx.conn, ~p"/floors/not-a-floor") end
  end

  test "follows the Floor live", ctx do
    view = open(ctx)

    {:ok, _} = CrossContext.update_floor(ctx.customer, ctx.floor, %{"name" => "Renamed"})

    assert shown(view)["name"] == "Renamed"
  end

  describe "editing" do
    test "opens with the name and the default Revision, and closes", ctx do
      view = open(ctx)
      assert edit(view) == nil

      render_hook(view, "open_edit", %{})
      name = ctx.floor.name

      assert %{
               "name" => ^name,
               "revisionId" => id,
               "revisions" => [%{"value" => id, "label" => "Revision 1"}],
               "confirming" => false
             } = edit(view)

      render_hook(view, "close_edit", %{})
      assert edit(view) == nil
    end

    test "saves the name", ctx do
      view = open_edit(ctx)

      save(view, ctx, "Renamed")

      assert edit(view) == nil
      assert shown(view)["name"] == "Renamed"
    end

    test "shows what is wrong with the name, until it is edited", ctx do
      view = open_edit(ctx)

      save(view, ctx, "")
      assert edit(view)["nameError"] == "can't be blank"
      assert shown(view)["name"] == ctx.floor.name

      render_hook(view, "change_floor", %{"floor" => params(ctx, "A")})
      assert %{"nameError" => nil, "name" => "A"} = edit(view)
    end

    test "says why a Revision cannot be the default", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Bare"})
      {:ok, second} = Revisions.fork_revision(ctx.customer, floor.default_revision_id)
      {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      render_hook(view, "open_edit", %{})

      render_hook(view, "save_floor", %{
        "floor" => %{"name" => "Bare", "default_revision_id" => to_string(second.id)}
      })

      assert edit(view)["revisionError"] =~ "Revision 2 cannot be the default"
      assert shown(view)["defaultRevision"] == 1
    end

    test "is not offered to a member, and is refused if they ask anyway", ctx do
      conn = log_in_user(build_conn(), AcceptanceFixtures.user(:member))
      {:ok, view, _html} = live(conn, ~p"/floors/#{ctx.floor.id}")
      refute shown(view)["editable"]

      render_hook(view, "open_edit", %{})
      save(view, ctx, "Mine now")

      assert edit(view)["error"] =~ "Only an Owner or an admin"
      assert shown(view)["name"] == ctx.floor.name
    end
  end

  describe "deleting" do
    test "asks first, then deletes and goes to the Floors list", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Doomed"})
      {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      render_hook(view, "open_edit", %{})

      render_hook(view, "ask_delete", %{})
      assert %{"confirming" => true, "floorName" => "Doomed"} = edit(view)

      render_hook(view, "keep_floor", %{})
      refute edit(view)["confirming"]

      render_hook(view, "ask_delete", %{})
      render_hook(view, "delete_floor", %{})

      assert_redirect(view, "/floors")
      assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(ctx.customer, floor.id) end
    end

    test "says that a Floor with Work Orders cannot be deleted", ctx do
      submit(ctx)
      settle(ctx)
      view = open_edit(ctx)

      render_hook(view, "ask_delete", %{})
      render_hook(view, "delete_floor", %{})

      assert %{"confirming" => false, "error" => error} = edit(view)
      assert error =~ "This Floor has Work Orders"
    end
  end

  describe "a Floor deleted while the page is open" do
    @describetag :capture_log

    setup ctx do
      Process.flag(:trap_exit, true)
      {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Vanishing"})
      {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{floor.id}")
      render_hook(view, "open_edit", %{})
      %{floor: floor, view: view, monitor: Process.monitor(view.pid)}
    end

    test "ends on the not found page at the next refresh", ctx do
      {:ok, _} =
        CrossContext.delete_floor(ctx.customer, Floors.get_floor!(ctx.customer, ctx.floor.id))

      assert_crashed_on_not_found(ctx)
    end

    test "ends on the not found page when saved", ctx do
      quietly_delete(ctx.floor)
      catch_exit(save(ctx.view, ctx, "Mine now"))

      assert_crashed_on_not_found(ctx)
    end
  end

  test "answers not found for a deleted Floor", ctx do
    {:ok, floor} = CrossContext.create_floor(ctx.customer, %{"name" => "Deleted elsewhere"})
    {:ok, _} = ByID.mark_floor_deleted(ctx.customer, floor.id)

    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{floor.id}") end
  end

  test "a visitor is sent to log in", ctx do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} =
             live(build_conn(), ~p"/floors/#{ctx.floor.id}")
  end

  defp quietly_delete(floor),
    do:
      Repo.update_all(from(f in Floor, where: f.id == ^floor.id),
        set: [deleted_at: DateTime.utc_now()]
      )

  defp assert_crashed_on_not_found(ctx) do
    monitor = ctx.monitor
    assert_receive {:DOWN, ^monitor, :process, _pid, {_exception, _stack}}
    assert_error_sent 404, fn -> get(ctx.conn, ~p"/floors/#{ctx.floor.id}") end
  end

  defp open(ctx) do
    {:ok, view, _html} = live(ctx.conn, ~p"/floors/#{ctx.floor.id}")
    view
  end

  defp open_edit(ctx) do
    view = open(ctx)
    render_hook(view, "open_edit", %{})
    view
  end

  defp params(ctx, name),
    do: %{"name" => name, "default_revision_id" => to_string(ctx.floor.default_revision_id)}

  defp save(view, ctx, name), do: render_hook(view, "save_floor", %{"floor" => params(ctx, name)})

  defp props(view), do: LiveSvelte.Test.get_svelte(view, name: "FloorSummary").props

  defp shown(view), do: props(view)["floor"]

  defp edit(view), do: props(view)["edit"]

  defp revision(view), do: props(view)["revision"]

  defp opened(view), do: props(view)["station"]

  defp numbers(view), do: Enum.map(revision(view)["choices"], & &1["number"])

  defp station_labels(view), do: labels(revision(view)["shape"])

  defp labels(nil), do: []

  defp labels(group) do
    own = if group["root"], do: [group["root"]["label"]], else: []

    own ++
      Enum.flat_map(group["sends"] ++ group["loose"], fn
        %{"station" => station} -> [station["label"]]
        %{"group" => below} -> labels(below)
      end)
  end

  defp shape_group(branches, id), do: Enum.find(branches, &(&1["id"] == id))

  defp top_group(ctx, revision_id) do
    {:ok, %{data: [group | _]}} = Revisions.list_groups(ctx.customer, revision_id, %{})
    group.id
  end

  defp group(ctx, revision_id, name, parent_id) do
    {:ok, group} =
      ByID.create_group(ctx.customer, revision_id, %{
        "name" => name,
        "parent_group_id" => parent_id
      })

    group
  end

  defp skill_upload(dir) do
    path = Path.join(dir, "playbook.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# playbook\n"}], [:compressed])

    %Plug.Upload{path: path, filename: "playbook.tar.gz", content_type: "application/gzip"}
  end

  defp station(ctx, revision_id, group_id, name, extra \\ %{}) do
    attrs = Map.merge(%{"group_id" => group_id, "name" => name}, extra)
    {:ok, station} = ByID.create_station(ctx.customer, revision_id, attrs)
    station
  end
end
