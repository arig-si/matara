defmodule Matara.Acceptance.StationWorkerVisibilityTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      owner_fixture: 0,
      user: 1,
      user_token: 1,
      request: 3,
      request: 4,
      resource: 3,
      resource: 4,
      runtime_fixture: 1
    ]

  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.WorkProjections

  @tag :tmp_dir
  test "a child runner sees its own work across REST, storage and History",
       %{tmp_dir: tmp_dir} do
    projections = WorkProjections.start()
    {owner_user, owner} = owner_fixture()
    scope = Accounts.scope_for_user(owner_user)
    %{"id" => floor_id} = resource(owner, :post, "/floors", %{"name" => "Worker visibility"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor_id}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    files = "/floors/#{floor_id}/files"
    stations = "/revisions/#{revision}/stations"
    skills = "/revisions/#{revision}/skills"
    upload_path = Path.join(tmp_dir, "attachment.txt")
    hidden = upload_file(scope, floor_id, upload_path, "root attachment")
    visible = upload_file(scope, floor_id, upload_path, "child attachment")
    archive = upload_skill(scope, revision, tmp_dir)

    %{"id" => first} =
      resource(owner, :post, stations, %{
        "group_id" => group,
        "name" => "customer",
        "prompt" => "Customer prompt"
      })

    %{"id" => second} =
      resource(owner, :post, stations, %{
        "group_id" => group,
        "name" => "supplier",
        "prompt" => "Supplier prompt",
        "skills" => ["assigned"]
      })

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => first})

    %{"id" => order_id, "root_item_id" => root} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor_id,
        "revision_id" => revision,
        "title" => "Release",
        "request" => "Prepare the release",
        "budget_nano" => 100,
        "attachments" => [
          %{"label" => "Root", "file_sha256" => hidden},
          %{"label" => "Input to pass on", "file_sha256" => visible}
        ]
      })

    runtime = runtime_fixture(owner_user)
    first_worker = resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]
    viewer = user_token(user(:viewer)).token

    root_item = "/items/#{root}"
    resource(first_worker, :post, root_item <> "/actions/commit", %{"understanding" => "Ready"})

    %{"id" => child_id} =
      resource(first_worker, :post, root_item <> "/children", %{
        "supplying_station_id" => second,
        "title" => "Child",
        "request" => "Prepare the child work",
        "budget_nano" => 10,
        "attachments" => [%{"label" => "Child", "file_sha256" => visible}]
      })

    worker = resource(runtime, :post, "/items/#{child_id}/runner-token", %{"run" => 1})["token"]

    assert resource(worker, :get, "/orders/#{order_id}")["id"] == order_id
    assert resource(worker, :get, "/orders") == []

    assert %{"data" => [%{"id" => ^child_id}], "next_after" => nil} =
             worker
             |> request(:get, "/orders/#{order_id}/items?limit=1")
             |> json_response(200)

    assert %{"id" => ^child_id} = resource(worker, :get, "/items/#{child_id}")

    assert_error_sent 404, fn -> request(worker, :get, "/items/#{root}") end

    assert_error_sent 404, fn -> request(first_worker, :get, "/items/#{child_id}") end

    assert [
             %{"id" => ^first} = peer,
             %{"id" => ^second, "prompt" => "Supplier prompt"}
           ] = resource(worker, :get, stations)

    for key <- ["prompt", "setup", "extensions", "mcp_servers"],
        do: refute(Map.has_key?(peer, key))

    assert [%{"id" => ^first, "prompt" => "Customer prompt"}, _] =
             resource(viewer, :get, stations)

    assert worker |> request(:get, files <> "/#{hidden}") |> response(404)
    assert worker |> request(:get, files <> "/#{visible}") |> response(200) == "child attachment"

    assert Enum.map(resource(worker, :get, files), & &1["sha256"]) == [visible]
    assert worker |> request(:get, files <> "/#{archive}") |> response(404)

    assert [%{"name" => "assigned", "file_sha256" => ^archive}] = resource(worker, :get, skills)
    assert resource(first_worker, :get, skills) == []
    assert_error_sent 404, fn -> request(first_worker, :get, skills <> "/assigned") end
    assert_error_sent 404, fn -> request(viewer, :get, skills <> "/assigned") end
    assert viewer |> request(:get, files <> "/#{archive}") |> response(404)
    assert viewer |> request(:get, files <> "/#{hidden}") |> response(200) == "root attachment"

    assert {:ok, first_scope} = CrossContext.authenticate_token(first_worker)
    assert {:ok, worker_scope} = CrossContext.authenticate_token(worker)
    assert {:ok, _} = Work.post_ask(first_scope, root, %{"text" => "Private root Ask"})
    WorkProjections.settle(projections)

    assert [%{"seq" => child_seq, "work_item_id" => ^child_id}] =
             resource(worker, :get, "/orders/#{order_id}/history?limit=1")

    assert {:ok, _} =
             Work.post_ask(first_scope, root, %{"text" => "Another private root Ask"})

    ask_attrs = %{"text" => "Child Ask", "wait" => true}
    assert {:ok, %{id: ask}} = Work.post_ask(worker_scope, child_id, ask_attrs)
    ask = to_string(ask)
    WorkProjections.settle(projections)

    assert [%{"id" => ^ask, "item_id" => ^child_id, "text" => "Child Ask"}] =
             resource(worker, :get, "/orders/#{order_id}/asks?limit=1")

    assert %{"wanted" => %{"reason" => "ask", "ask_id" => ^ask}} =
             resource(worker, :get, "/items/#{child_id}")

    assert [%{"work_item_id" => ^child_id, "kind" => "ask_asked"}] =
             resource(worker, :get, "/orders/#{order_id}/history?after=#{child_seq}")

    assert %{"data" => [%{"id" => ^ask, "regarding_id" => nil}], "next_after" => nil} =
             first_worker
             |> request(:get, "/orders/#{order_id}/asks?state=open&addressed_to=me&limit=1")
             |> json_response(200)

    assert [] =
             resource(
               first_worker,
               :get,
               "/orders/#{order_id}/asks?state=open&addressed_to=me&after=#{ask}&limit=1"
             )

    assert first_worker |> request(:get, "/orders/#{order_id}/questions") |> response(404)

    assert first_worker
           |> request(:put, "/questions/#{ask}/answer", %{"answer" => "Yes"})
           |> response(404)

    assert %{"id" => ^ask, "answer" => "Yes", "state" => "answered", "regarding_id" => nil} =
             resource(first_worker, :put, "/asks/#{ask}/answer", %{"answer" => "Yes"})
  end

  defp upload_skill(scope, revision, tmp_dir) do
    path = Path.join(tmp_dir, "assigned.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"SKILL.md", "# Assigned\n"}], [:compressed])

    upload = %Plug.Upload{
      path: path,
      content_type: "application/gzip",
      filename: "assigned.tar.gz"
    }

    assert %{sha256: digest} =
             put_skill_file!(scope, revision, "assigned", upload)

    digest
  end

  defp upload_file(scope, floor_id, path, bytes) do
    File.write!(path, bytes)
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: "attachment.txt"}
    assert {:ok, %{sha256: digest}} = Floors.put_file(scope, floor_id, upload)
    digest
  end

  defp put_skill_file!(scope, revision, name, upload) do
    {:ok, skill} = ByID.put_skill(scope, revision, name, upload)
    Revisions.get_skill_file!(scope, skill)
  end
end
