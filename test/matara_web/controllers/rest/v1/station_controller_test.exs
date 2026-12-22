defmodule MataraWeb.Rest.V1.StationControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Revisions

  @crm %{
    "name" => "crm",
    "url" => "http://host.docker.internal:8787/mcp?region=west%20coast",
    "headers" => %{"X-Tenant" => "acme\twest", "X-Empty" => ""}
  }
  @create_attrs %{
    "name" => "sales",
    "mcp_servers" => [@crm],
    "profiles" => [
      %{
        "name" => "codex",
        "harness" => "codex",
        "model" => "example",
        "when" => "By default",
        "recommended" => true
      }
    ]
  }
  @update_attrs %{"job" => "Clerk"}
  @invalid_attrs %{"name" => nil, "mcp_servers" => nil}

  setup :register_and_authorize_owner
  setup :create_revision

  describe "index" do
    setup [:create_station]

    test "lists all stations", %{conn: conn, revision: revision} do
      conn = get(conn, ~p"/rest/v1/revisions/#{revision}/stations")
      stations = json_response(conn, 200)["data"]
      assert %{"mcp_servers" => [@crm]} = Enum.find(stations, &(&1["name"] == "sales"))
      assert_operation_response(conn, "list_stations")
    end
  end

  describe "create station" do
    test "renders station when data is valid", %{conn: conn, revision: revision, group: group} do
      attrs = Map.put(@create_attrs, "group_id", group)
      conn = post(conn, ~p"/rest/v1/revisions/#{revision}/stations", JSON.encode!(attrs))

      assert %{"name" => "sales", "group_id" => ^group, "mcp_servers" => [@crm]} =
               json_response(conn, 201)["data"]

      assert_operation_response(conn, "create_station")
    end

    test "stores and returns the worker as written", %{
      conn: conn,
      revision: revision,
      group: group
    } do
      worker = %{
        "llm" => %{
          "harness" => %{"claude-code" => %{"model" => "claude-sonnet-5-5"}},
          "workbench" => %{"requires" => %{"gpu" => "nvidia"}}
        }
      }

      attrs = %{"name" => "gpu", "group_id" => group, "worker" => worker}
      conn = post(conn, ~p"/rest/v1/revisions/#{revision}/stations", JSON.encode!(attrs))

      assert %{"worker" => ^worker} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "create_station")
    end

    test "returns the Ducktory Harness for a Station without a worker", %{
      conn: conn,
      revision: revision,
      group: group
    } do
      attrs = %{"name" => "plain", "group_id" => group}
      conn = post(conn, ~p"/rest/v1/revisions/#{revision}/stations", JSON.encode!(attrs))

      assert %{"worker" => %{"llm" => %{"harness" => %{"ducktory" => %{}}, "workbench" => nil}}} =
               json_response(conn, 201)["data"]
    end

    test "refuses a worker with another key or a harness with two keys", %{
      conn: conn,
      revision: revision,
      group: group
    } do
      for worker <- [
            %{"human" => %{}},
            %{"llm" => %{"harness" => %{"codex" => %{}, "ducktory" => %{}}}},
            %{"llm" => %{"harness" => %{}}},
            %{
              "llm" => %{
                "harness" => %{"codex" => %{}},
                "workbench" => %{"requires" => %{"a" => 1}}
              }
            }
          ] do
        attrs = %{"name" => "bad", "group_id" => group, "worker" => worker}
        conn = post(conn, ~p"/rest/v1/revisions/#{revision}/stations", JSON.encode!(attrs))
        assert json_response(conn, 422)["errors"] != %{}
      end
    end

    test "renders errors when data is invalid", %{conn: conn, revision: revision} do
      conn = post(conn, ~p"/rest/v1/revisions/#{revision}/stations", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end

    test "accepts a setup script and Extension data up to the REST body limit", %{
      conn: conn,
      revision: revision,
      group: group
    } do
      setup = String.duplicate(" ", 100_001)
      extensions = %{"com.example.tickets" => %{"value" => String.duplicate("x", 4_097)}}

      attrs =
        Map.merge(@create_attrs, %{
          "group_id" => group,
          "setup" => setup,
          "extensions" => extensions
        })

      conn = post(conn, ~p"/rest/v1/revisions/#{revision}/stations", JSON.encode!(attrs))
      data = json_response(conn, 201)["data"]
      assert data["setup"] == setup
      assert data["extensions"] == extensions
    end
  end

  describe "update station" do
    setup [:create_station]

    test "renders station when data is valid", %{conn: conn, station: id} do
      conn = patch(conn, ~p"/rest/v1/stations/#{id}", JSON.encode!(@update_attrs))

      assert %{"id" => ^id, "job" => "Clerk", "mcp_servers" => [@crm]} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "update_station")
    end

    test "renders errors when data is invalid", %{conn: conn, station: id} do
      conn = patch(conn, ~p"/rest/v1/stations/#{id}", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "delete station" do
    setup [:create_station]

    test "deletes chosen station", %{conn: conn, revision: revision, station: id} do
      conn = delete(conn, ~p"/rest/v1/stations/#{id}")
      assert %{"id" => ^id} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "delete_station")

      conn = get(conn, ~p"/rest/v1/revisions/#{revision}/stations")
      assert [%{"name" => "lead"}] = json_response(conn, 200)["data"]
    end
  end

  defp create_revision(%{scope: scope}) do
    {:ok, floor} = Matara.CrossContext.create_floor(scope, %{"name" => "Station requests"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(scope, revision, %{})
    attrs = %{"revision_id" => revision, "group_id" => group.id, "name" => "lead"}
    {:ok, _root} = Revisions.create_station(scope, attrs)
    %{revision: revision, group: group.id}
  end

  defp create_station(%{scope: scope, revision: revision, group: group}) do
    attrs = Map.merge(@create_attrs, %{"revision_id" => revision, "group_id" => group})
    {:ok, station} = Revisions.create_station(scope, attrs)
    %{station: station.id}
  end
end
