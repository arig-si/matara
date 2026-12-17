defmodule Matara.Acceptance.StationWorkerVisibilityTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      owner_fixture: 0,
      user: 1,
      user_token: 1,
      request: 3,
      resource: 3,
      resource: 4,
      runtime_fixture: 1,
      runtime_resource: 4
    ]

  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  @tag :tmp_dir
  test "a child Worker reads only its own input Files, and Asks its customer",
       %{tmp_dir: tmp_dir} do
    subscribers = WorkSubscribers.start()

    start_supervised!(
      EventStore.subscriber_spec(Projections.Attachments.projection(),
        callers: [self()],
        listen: false,
        poll_interval: :infinity
      )
    )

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

    %{"root_item_id" => root} =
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

    first_worker =
      runtime_resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]

    viewer = user_token(user(:viewer)).token

    assert {:ok, first_scope} = CrossContext.authenticate_token(first_worker)
    assert {:ok, _} = Work.act(first_scope, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{id: child_id}} =
             Work.create_child(first_scope, root, %{
               "supplying_station_id" => second,
               "title" => "Child",
               "request" => "Prepare the child work",
               "budget_nano" => 10,
               "attachments" => [%{"label" => "Child", "file_sha256" => visible}]
             })

    child_id = to_string(child_id)

    worker =
      runtime_resource(runtime, :post, "/items/#{child_id}/runner-token", %{"run" => 1})["token"]

    assert worker |> attachment(visible) |> response(200) == "child attachment"
    assert worker |> attachment(hidden) |> response(404)
    assert worker |> attachment(archive) |> response(404)

    assert [%{"id" => ^first, "prompt" => "Customer prompt"}, _] =
             resource(viewer, :get, stations)

    assert_error_sent 404, fn -> request(viewer, :get, skills <> "/assigned") end
    assert viewer |> request(:get, files <> "/#{archive}") |> response(404)
    assert viewer |> request(:get, files <> "/#{hidden}") |> response(200) == "root attachment"

    assert {:ok, worker_scope} = CrossContext.authenticate_token(worker)
    ask_attrs = %{"text" => "Child Ask", "wait" => true}
    assert {:ok, %{id: ask}} = post_ask(worker_scope, child_id, ask_attrs)
    WorkSubscribers.settle(subscribers)

    assert {:ok, _, _version} = answer_ask(first_scope, to_string(ask), %{"answer" => "Yes"})
    assert {:ok, %{state: :answered}} = Work.get_ask(first_scope, ask)
  end

  defp attachment(token, sha256) do
    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> get("/worker/v1/attachments/#{sha256}")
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
