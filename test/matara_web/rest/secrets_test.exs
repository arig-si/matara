defmodule MataraWeb.Rest.SecretsTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Floors
  alias Matara.Floors.Secret
  alias Matara.Repo
  alias Matara.Revisions

  setup do
    {owner, token} = owner_fixture()

    %{"id" => floor, "default_revision_id" => revision} =
      resource(token, :post, "/floors", %{"name" => "Sales Floor"})

    %{
      owner: owner,
      token: token,
      floor: floor,
      revision: revision,
      path: "/floors/#{floor}/secrets"
    }
  end

  test "stores ciphertext and resolves only this Floor's current referenced value", %{
    token: token,
    floor: floor,
    path: path
  } do
    value = "Bearer crm\tfixture"
    resource(token, :put, path <> "/crm-token", %{"value" => value})
    resource(token, :put, path <> "/crm-unused", %{"value" => "Bearer unused"})

    row = Repo.get_by!(Secret, floor_id: floor, name: "crm-token")
    refute row.ciphertext =~ value
    refute inspect(row) =~ row.ciphertext

    headers = %{"X-Tenant" => "acme", "Authorization" => %{"secret" => "crm-token"}}

    assert {:ok, [{"authorization", ^value}, {"x-tenant", "acme"}]} =
             Floors.resolve_secret_headers(floor, headers)

    other = resource(token, :post, "/floors", %{"name" => "Other Floor"})["id"]

    assert {:error, {:missing_secret, "crm-token"}} =
             Floors.resolve_secret_headers(other, headers)

    other_headers = Map.put(headers, "X-Other", %{"secret" => "crm-z-token"})

    assert {:error, {:missing_secret, "crm-token"}} =
             Floors.resolve_secret_headers(other, other_headers)

    assert resource(token, :get, "/floors/#{other}/secrets") == []

    replacement = "Bearer replacement"
    resource(token, :put, path <> "/crm-token", %{"value" => replacement})

    assert {:ok, [{"authorization", ^replacement}, {"x-tenant", "acme"}]} =
             Floors.resolve_secret_headers(floor, headers)

    Repo.update_all(Secret, set: [ciphertext: "corrupt"])
    assert {:error, :secret_unavailable} = Floors.resolve_secret_headers(floor, headers)

    assert {:ok, [{"x-tenant", "acme"}]} =
             Floors.resolve_secret_headers(floor, %{"X-Tenant" => "acme"})
  end

  describe "secrets key" do
    setup %{token: token, path: path} do
      resource(token, :put, path <> "/crm-token", %{"value" => "Bearer keyed"})
      original = Application.fetch_env!(:matara, :secrets_key)

      on_exit(fn ->
        Application.put_env(:matara, :secrets_key, original)
        Application.delete_env(:matara, :secrets_key_previous)
      end)

      %{original: original, headers: %{"Authorization" => %{"secret" => "crm-token"}}}
    end

    test "rotating SECRET_KEY_BASE leaves stored secrets readable", %{floor: floor, headers: h} do
      endpoint = Application.fetch_env!(:matara, MataraWeb.Endpoint)
      on_exit(fn -> Application.put_env(:matara, MataraWeb.Endpoint, endpoint) end)

      Application.put_env(
        :matara,
        MataraWeb.Endpoint,
        Keyword.put(endpoint, :secret_key_base, String.duplicate("rotated-", 12))
      )

      assert {:ok, [{"authorization", "Bearer keyed"}]} = Floors.resolve_secret_headers(floor, h)
    end

    test "a wrong key gives secret_unavailable and no value", %{floor: floor, headers: h} do
      Application.put_env(:matara, :secrets_key, String.duplicate("w", 40))
      assert {:error, :secret_unavailable} = Floors.resolve_secret_headers(floor, h)
    end
  end

  test "Runtime and Runner credentials cannot access secret routes", context do
    %{owner: owner, token: token, revision: revision, path: path, floor: floor} = context
    runtime = runtime_fixture(owner)
    station(token, revision, [])
    root = token |> submit(floor) |> json_response(201) |> get_in(["data", "root_item_id"])

    runner =
      runtime_resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]

    for credential <- [runner, runtime] do
      assert credential |> request(:get, path) |> json_response(403)

      assert credential
             |> request(:put, path <> "/crm-token", %{"value" => "Bearer fixture"})
             |> json_response(403)

      assert credential |> request(:delete, path <> "/crm-token") |> json_response(403)

      assert credential
             |> request(:get, "/revisions/#{revision}/secret-references")
             |> json_response(403)
    end
  end

  test "submission rolls back the freeze for a missing secret",
       %{
         owner: owner,
         token: token,
         path: path,
         floor: floor,
         revision: revision
       } do
    station(token, revision, [crm()])
    station(token, revision, [crm()], "support")
    value = "Bearer crm fixture private value"
    status = "/revisions/#{revision}/secret-references"

    assert %{
             "errors" => %{
               "detail" => "Station sales requires Floor secret crm-token, which is not set."
             }
           } =
             token |> submit(floor) |> json_response(409)

    assert %{frozen: false} =
             Revisions.get_revision!(Matara.Accounts.scope_for_user(owner), revision)

    assert resource(token, :get, "/orders") == []
    response = request(token, :get, status <> "?limit=1")

    assert %{"data" => [%{"name" => "crm-token", "set" => false}], "next_after" => nil} =
             json_response(response, 200)

    assert_operation_response(response, "list_secret_references")

    resource(token, :put, path <> "/crm-unused", %{"value" => "Bearer unused"})
    resource(token, :put, path <> "/crm-token", %{"value" => value})
    assert resource(token, :get, status) == [%{"name" => "crm-token", "set" => true}]
    assert token |> submit(floor) |> json_response(201)

    fork = resource(token, :post, "/revisions/#{revision}/fork")["id"]

    assert resource(token, :get, "/revisions/#{fork}/secret-references") == [
             %{"name" => "crm-token", "set" => true}
           ]

    resource(token, :delete, path <> "/crm-token")
    assert token |> submit(floor) |> json_response(409)
  end

  defp crm do
    %{
      "name" => "crm",
      "url" => "http://host.docker.internal:8787/mcp",
      "headers" => %{"Authorization" => %{"secret" => "crm-token"}, "X-Tenant" => "acme"}
    }
  end

  defp station(token, revision, servers, name \\ "sales") do
    [%{"id" => group}] = resource(token, :get, "/revisions/#{revision}/groups")

    resource(token, :post, "/revisions/#{revision}/stations", %{
      "name" => name,
      "group_id" => group,
      "mcp_servers" => servers,
      "profiles" => [
        %{
          "name" => "standard",
          "model" => "gpt-6.2-sol",
          "when" => "Normal work",
          "harness" => "codex",
          "recommended" => true
        }
      ]
    })
  end

  defp submit(token, floor) do
    request(token, :post, "/orders", %{
      "floor_id" => floor,
      "title" => "CRM request",
      "request" => "Look up a CRM record",
      "budget_nano" => 100
    })
  end
end
