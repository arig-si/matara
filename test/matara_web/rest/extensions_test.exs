defmodule MataraWeb.Rest.ExtensionsTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.Runtime, only: [extension_for_runner: 3]
  import OpenApiSpex.TestAssertions

  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Extensions.Extension
  alias Matara.Repo
  alias Matara.Revisions

  @registry "/extensions"
  @identifier "com.example.tickets"
  @path @registry <> "/" <> @identifier
  @address "https://tickets.example/api%2Fv1/"
  @data %{
    @identifier => %{
      "queues" => ["billing", "returns"],
      "may" => %{"read" => true, "other" => nil},
      "escaped" => "\u0000"
    }
  }
  @setup "mkdir -p ~/.config/tickets\n\nprintf ready\n"

  setup do
    {user, owner} = owner_fixture()

    %{"id" => floor, "default_revision_id" => revision} =
      resource(owner, :post, "/floors", %{"name" => "Tickets Floor"})

    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")
    %{user: user, owner: owner, floor: floor, revision: revision, group: group}
  end

  test "submit rolls back the freeze and references deduplicate and page", ctx do
    station(ctx, "zz", %{"com.example.a" => %{}})
    station(ctx, "aa", %{"com.example.z" => %{}, @identifier => @data[@identifier]})
    station(ctx, "backup", @data)

    assert %{
             "errors" => %{
               "detail" =>
                 "Station aa requires Extension #{@identifier}, which is not registered."
             }
           } =
             ctx |> submit() |> json_response(409)

    assert %{frozen: false} =
             Revisions.get_revision!(Accounts.scope_for_user(ctx.user), ctx.revision)

    assert resource(ctx.owner, :get, "/orders") == []

    viewer = user_token(user(:viewer)).token
    status = "/revisions/#{ctx.revision}/extension-references"
    page = request(viewer, :get, status <> "?limit=1")
    assert_operation_response(page, "list_extension_references")

    assert %{
             "data" => [%{"identifier" => "com.example.a", "registered" => false}],
             "next_after" => "com.example.a"
           } =
             json_response(page, 200)

    assert %{
             "data" => [
               %{"identifier" => @identifier, "registered" => false},
               %{"identifier" => "com.example.z", "registered" => false}
             ],
             "next_after" => nil
           } =
             viewer |> request(:get, status <> "?after=com.example.a") |> json_response(200)

    register(ctx.owner, @path, @address)
    resource(ctx.owner, :delete, @path)
  end

  test "Station declarations retain, fork and clear opaque values and reject effective remote profiles",
       ctx do
    %{"id" => id, "extensions" => @data, "setup" => @setup} =
      station(ctx, "clerk", @data, @setup)

    path = "/stations/#{id}"

    assert %{"extensions" => @data, "setup" => @setup} =
             resource(ctx.owner, :patch, path, %{"job" => "Clerk"})

    fork = resource(ctx.owner, :post, "/revisions/#{ctx.revision}/fork")["id"]
    response = request(ctx.owner, :get, "/revisions/#{fork}/stations")
    assert_operation_response(response, "list_stations")
    assert [%{"extensions" => @data, "setup" => @setup}] = json_response(response, 200)["data"]

    remote = profile("remote-acp", false)
    mixed = [profile("codex"), remote]

    assert %{"errors" => %{"extensions" => [_], "setup" => [_]}} =
             ctx.owner |> request(:patch, path, %{"profiles" => mixed}) |> json_response(422)

    assert %{"extensions" => empty, "setup" => nil} =
             resource(ctx.owner, :patch, path, %{
               "profiles" => mixed,
               "extensions" => %{},
               "setup" => nil
             })

    assert empty == %{}

    assert %{"errors" => %{"extensions" => [_], "setup" => [_]}} =
             ctx.owner
             |> request(:patch, path, %{"extensions" => %{}, "setup" => ""})
             |> json_response(422)

    for {field, value} <- [
          {"extensions", nil},
          {"extensions", []},
          {"extensions", %{"invalid" => %{}}},
          {"extensions", %{@identifier => []}},
          {"setup", "a\u0000b"},
          {"setup", 2}
        ] do
      assert %{"errors" => %{^field => [_]}} =
               ctx.owner |> request(:patch, path, %{field => value}) |> json_response(422)
    end
  end

  test "lookup uses the pinned Station, current Floor and rotated registration with the current run",
       ctx do
    %{"id" => station_id} = station(ctx, "clerk", @data, @setup)
    register(ctx.owner, @path, @address)
    %{"id" => order, "root_item_id" => item} = json_response(submit(ctx), 201)["data"]
    runtime = runtime_fixture(ctx.user)

    runner =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})["token"]

    {:ok, scope} = CrossContext.authenticate_token(runner)

    assert runner |> request(:get, @registry) |> json_response(403)

    assert runner
           |> request(:get, "/revisions/#{ctx.revision}/extension-references")
           |> json_response(403)

    assert {:error, :not_found} =
             extension_for_runner(scope, Ecto.UUID.generate(), @identifier)

    register(ctx.owner, "/extensions/com.example.other", @address)

    assert {:error, :undeclared_extension} =
             extension_for_runner(scope, item, "com.example.other")

    updated_address = "https://new.example/path"
    replacement = register(ctx.owner, @path, updated_address)
    stored = Repo.get!(Extension, @identifier)

    ciphertext_hidden? =
      not String.contains?(stored.ciphertext, replacement["key"]) and
        not String.contains?(inspect(stored), stored.ciphertext)

    assert ciphertext_hidden?

    initial = extension_for_runner(scope, item, @identifier)
    assert {:ok, %{context: %{"run" => 1}}} = initial

    fork = resource(ctx.owner, :post, "/revisions/#{ctx.revision}/fork")["id"]
    [%{"id" => forked_station}] = resource(ctx.owner, :get, "/revisions/#{fork}/stations")
    resource(ctx.owner, :patch, "/stations/#{forked_station}", %{"extensions" => %{}})

    resource(ctx.owner, :patch, "/floors/#{ctx.floor}", %{
      "name" => "Renamed Tickets Floor",
      "default_revision_id" => fork
    })

    runtime_resource(runtime, :put, "/items/#{item}/run/state", %{
      "value" => "running",
      "run" => 1
    })

    next = runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 2})["token"]
    Oban.drain_queue(queue: :default, with_safety: false)

    assert {:error, :not_found} = CrossContext.refresh_scope(scope)
    {:ok, scope} = CrossContext.authenticate_token(next)

    assert {:ok,
            %{address: ^updated_address, station_data: station_data, context: context} = dispatch} =
             extension_for_runner(scope, item, @identifier)

    key_matches? = dispatch.key == replacement["key"]
    assert key_matches?
    assert station_data == @data[@identifier]

    assert context == %{
             "floor_id" => ctx.floor,
             "floor_name" => "Renamed Tickets Floor",
             "revision_id" => ctx.revision,
             "revision_number" => 1,
             "station_id" => station_id,
             "station_name" => "clerk",
             "work_order_id" => uuid(order),
             "work_item_id" => uuid(item),
             "run" => 2
           }

    Repo.update_all(Extension, set: [ciphertext: "corrupt"])

    assert {:error, :extension_unavailable} =
             extension_for_runner(scope, item, @identifier)

    resource(ctx.owner, :delete, @path)

    assert {:error, :unregistered_extension} =
             extension_for_runner(scope, item, @identifier)

    resource(ctx.owner, :post, "/items/#{item}/actions/cancel")

    assert {:error, :item_ended} = extension_for_runner(scope, item, @identifier)
  end

  defp uuid(id), do: id |> TypeID.from_string!() |> TypeID.uuid()

  defp register(owner, path, address), do: resource(owner, :put, path, %{"address" => address})

  defp station(ctx, name, extensions, setup \\ nil) do
    attrs = %{
      "group_id" => ctx.group,
      "name" => name,
      "profiles" => [profile("codex")],
      "extensions" => extensions,
      "setup" => setup
    }

    resource(ctx.owner, :post, "/revisions/#{ctx.revision}/stations", attrs)
  end

  defp profile(harness, recommended \\ true),
    do: %{
      "name" => harness,
      "harness" => harness,
      "model" => "gpt-6.2-sol",
      "when" => "Always",
      "recommended" => recommended
    }

  defp submit(ctx) do
    request(ctx.owner, :post, "/orders", %{
      "floor_id" => ctx.floor,
      "title" => "Ticket",
      "request" => "Read a ticket",
      "budget_nano" => 100
    })
  end
end
