defmodule Matara.Revisions.UseCases.StationsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Repo
  alias Matara.Revisions

  @crm %{
    "name" => "crm",
    "url" => "http://host.docker.internal:8787/mcp",
    "headers" => %{"Authorization" => %{"secret" => "crm-token"}, "X-Tenant" => "acme"}
  }

  @extensions %{"com.example.tickets" => %{"queues" => ["billing"], "escaped" => "\u0000"}}
  @setup "mkdir -p ~/.config/tickets\n\nprintf ready\n"

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "CRM Floor"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})

    %{
      owner: owner,
      floor: floor.id,
      attrs: %{
        "revision_id" => revision,
        "group_id" => group.id,
        "name" => "sales",
        "profiles" => [profile("codex", true)]
      }
    }
  end

  describe "worker" do
    test "is read through the Station's accessors", ctx do
      worker = %{
        "llm" => %{
          "harness" => %{"codex" => %{"model" => "example", "anything" => [1]}},
          "workbench" => %{"requires" => %{"gpu" => "nvidia"}}
        }
      }

      assert {:ok, station} =
               Revisions.create_station(ctx.owner, Map.put(ctx.attrs, "worker", worker))

      station = Repo.get!(Revisions.Station, station.id)

      assert Revisions.Station.harness_name(station) == "codex"

      assert Revisions.Station.harness_settings(station) == %{
               "model" => "example",
               "anything" => [1]
             }

      assert Revisions.Station.required_labels(station) == %{"gpu" => "nvidia"}
    end

    test "defaults to the Ducktory Harness without settings or requirements", ctx do
      assert {:ok, station} = Revisions.create_station(ctx.owner, ctx.attrs)
      station = Repo.get!(Revisions.Station, station.id)

      assert Revisions.Station.harness_name(station) == "ducktory"
      assert Revisions.Station.harness_settings(station) == %{}
      assert Revisions.Station.required_labels(station) == %{}
    end

    test "reads as the Ducktory default when the database holds its default", ctx do
      {:ok, station} = Revisions.create_station(ctx.owner, ctx.attrs)

      Repo.query!("UPDATE stations SET worker = DEFAULT WHERE id = $1", [
        Ecto.UUID.dump!(station.id)
      ])

      station = Repo.get!(Revisions.Station, station.id)

      assert Revisions.Station.harness_name(station) == "ducktory"
      assert Revisions.Station.required_labels(station) == %{}
    end

    test "is replaced whole on update", ctx do
      worker = %{
        "llm" => %{
          "harness" => %{"codex" => %{}},
          "workbench" => %{"requires" => %{"gpu" => "nvidia"}}
        }
      }

      {:ok, station} = Revisions.create_station(ctx.owner, Map.put(ctx.attrs, "worker", worker))

      {:ok, station} =
        Revisions.update_station(ctx.owner, station, %{
          "worker" => %{"llm" => %{"harness" => %{"codex" => %{}}}}
        })

      assert Revisions.Station.required_labels(station) == %{}
      assert Revisions.Station.harness_name(station) == "codex"

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, station, %{"worker" => %{}})

      assert %{worker: _} = errors_on(changeset)
    end

    test "refuses null, oversized and nameless labels", ctx do
      for requires <- [
            nil,
            %{"" => "x"},
            %{"gpu" => String.duplicate("x", 201)},
            %{String.duplicate("n", 101) => "x"},
            Map.new(1..51, &{"label#{&1}", "x"})
          ] do
        worker = %{
          "llm" => %{"harness" => %{"codex" => %{}}, "workbench" => %{"requires" => requires}}
        }

        assert {:error, changeset} =
                 Revisions.create_station(ctx.owner, Map.put(ctx.attrs, "worker", worker))

        assert %{worker: _} = errors_on(changeset)
      end
    end

    test "is left out of the handoff destinations", ctx do
      {:ok, root} = Revisions.create_station(ctx.owner, ctx.attrs)
      worker = %{"llm" => %{"harness" => %{"codex" => %{"secret" => "x"}}}}

      {:ok, _peer} =
        Revisions.create_station(
          ctx.owner,
          Map.put(%{ctx.attrs | "name" => "peer"}, "worker", worker)
        )

      assert {:ok, [destination]} = Revisions.list_handoff_destinations(ctx.owner, root.id)
      refute Map.has_key?(destination, :worker)
    end

    test "is refused with another worker kind, an unknown key or a non-object", ctx do
      for worker <- [
            %{"human" => %{}},
            %{"llm" => %{"harness" => %{"a" => %{}}, "x" => 1}},
            "llm"
          ] do
        assert {:error, changeset} =
                 Revisions.create_station(ctx.owner, Map.put(ctx.attrs, "worker", worker))

        assert %{worker: _} = errors_on(changeset)
      end
    end
  end

  describe "create_station/2" do
    test "with invalid harness settings names the invalid field", ctx do
      profile = fn harness, settings ->
        %{
          "name" => String.replace(harness, "_", "-"),
          "model" => "example",
          "when" => "By default",
          "harness" => harness,
          "recommended" => harness == "codex",
          "harness_settings" => settings
        }
      end

      claude = %{
        "mode" => "default",
        "settings_json" => %{"permissions" => %{"allow" => ["mcp__matara__*"]}}
      }

      approvals = %{
        "default_tools_approval_mode" => "prompt",
        "tools" => %{"lookup" => %{"approval_mode" => "approve"}}
      }

      codex = %{
        "mode" => "permission-profile:container",
        "mcp_approvals" => %{"crm" => approvals}
      }

      attrs = fn profiles ->
        Map.merge(ctx.attrs, %{
          "profiles" => profiles,
          "mcp_servers" => [%{"name" => "crm", "url" => "http://host.docker.internal:8787/mcp"}]
        })
      end

      for {harness, invalid, field} <- [
            {"claude_code", %{"mode" => "manual"}, "mode"},
            {"claude_code", %{"settings_json" => []}, "settings_json"},
            {"codex", %{"mode" => "default"}, "mode"},
            {"codex", %{"mcp_servers" => %{}}, "mcp_servers"},
            {"codex", %{"mcp_approvals" => %{"matara" => approvals}}, "mcp_approvals.matara"},
            {"codex", %{"mcp_approvals" => %{"undeclared" => approvals}},
             "mcp_approvals.undeclared"},
            {"codex", put_in(codex, ["mcp_approvals", "crm", "url"], "http://example.test"),
             "mcp_approvals.crm.url"},
            {"codex", put_in(codex, ["mcp_approvals", "crm", "tools", "lookup"], %{}),
             "mcp_approvals.crm.tools.lookup.approval_mode"},
            {"codex",
             put_in(codex, ["mcp_approvals", "crm", "tools", "lookup", "approval_mode"], "ask"),
             "mcp_approvals.crm.tools.lookup.approval_mode"}
          ] do
        assert {:error, changeset} =
                 Revisions.create_station(
                   ctx.owner,
                   attrs.([%{profile.(harness, invalid) | "recommended" => true}])
                 )

        assert [message] = profile_errors(changeset)
        assert String.starts_with?(message, "harness_settings #{field} ")
      end

      assert {:ok, station} =
               Revisions.create_station(
                 ctx.owner,
                 attrs.([profile.("claude_code", claude), profile.("codex", codex)])
               )

      assert %{"claude_code" => ^claude, "codex" => ^codex} =
               Map.new(station.profiles, &{to_string(&1.harness), &1.harness_settings})
    end

    test "with invalid MCP server declarations names the indexed field without header values",
         ctx do
      for {servers, field} <- [
            {nil, "must be an array"},
            {[%{}], "[0].name"},
            {[%{@crm | "name" => "Matara"}], "[0].name"},
            {[%{@crm | "name" => "matara"}], "[0].name"},
            {[@crm, @crm], "[1].name"},
            {[%{@crm | "url" => "mailto:crm@example.test"}], "[0].url"},
            {[%{@crm | "url" => "https:///mcp"}], "[0].url"},
            {[%{@crm | "url" => "http://user@example.test/mcp"}], "[0].url"},
            {[%{@crm | "url" => "http://example.test/mcp#fragment"}], "[0].url"},
            {[%{@crm | "headers" => nil}], "[0].headers"},
            {[%{@crm | "headers" => %{"Content-Length" => "0"}}], "[0].headers"},
            {[%{@crm | "headers" => %{"MCP-Session-Id" => "value"}}], "[0].headers"},
            {[%{@crm | "headers" => %{"X Tenant" => "acme"}}], "[0].headers"},
            {[%{@crm | "headers" => %{"X-Tenant" => "acme", "x-tenant" => "other"}}],
             "[0].headers"},
            {[%{@crm | "headers" => %{"X-Tenant" => "sensitive\r\nvalue"}}],
             "[0].headers.X-Tenant"},
            {[%{@crm | "headers" => %{"X-Tenant" => "sensitive-é"}}], "[0].headers.X-Tenant"},
            {[%{@crm | "headers" => %{"X-Tenant" => " sensitive"}}], "[0].headers.X-Tenant"},
            {[%{@crm | "headers" => %{"Authorization" => %{"secret" => "bad Key"}}}],
             "[0].headers.Authorization"},
            {[
               %{
                 @crm
                 | "headers" => %{
                     "Authorization" => %{"secret" => "crm-token", "value" => "sensitive"}
                   }
               }
             ], "[0].headers.Authorization"}
          ] do
        assert {:error, changeset} =
                 Revisions.create_station(ctx.owner, Map.put(ctx.attrs, "mcp_servers", servers))

        assert %{mcp_servers: messages} = errors_on(changeset)
        assert Enum.any?(messages, &String.contains?(&1, field))
        refute inspect(messages) =~ "sensitive"
      end
    end
  end

  describe "update_station/3" do
    test "validates the final Profiles and MCP servers together", ctx do
      servers = [@crm]
      approvals = %{"mcp_approvals" => %{"crm" => %{"default_tools_approval_mode" => "prompt"}}}
      codex = Map.put(profile("codex", true), "harness_settings", approvals)
      claude = profile("claude-code", false)
      remote = profile("remote-acp", false)
      attrs = Map.merge(ctx.attrs, %{"mcp_servers" => servers, "profiles" => [codex, claude]})

      assert {:ok, station} = Revisions.create_station(ctx.owner, attrs)
      assert {:ok, station} = Revisions.update_station(ctx.owner, station, %{"skills" => []})
      assert [%{"name" => "crm"}] = station.mcp_servers

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, station, %{"profiles" => [codex, remote]})

      assert %{mcp_servers: [message]} = errors_on(changeset)
      assert message =~ "remote-acp"

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, station, %{"mcp_servers" => []})

      assert %{profiles: [message]} = errors_on(changeset)
      assert message =~ "mcp_approvals.crm"

      assert {:ok, station} =
               Revisions.update_station(ctx.owner, station, %{
                 "mcp_servers" => [],
                 "profiles" => [%{remote | "recommended" => true}]
               })

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, station, %{"mcp_servers" => servers})

      assert %{mcp_servers: [_]} = errors_on(changeset)

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, station, %{
                 "mcp_servers" => servers,
                 "profiles" => [profile("other", true)]
               })

      assert %{mcp_servers: [_]} = errors_on(changeset)
    end
  end

  describe "update_station/3 with Extensions and setup" do
    setup ctx do
      attrs = Map.merge(ctx.attrs, %{"extensions" => @extensions, "setup" => @setup})
      {:ok, station} = Revisions.create_station(ctx.owner, attrs)
      %{station: station}
    end

    test "keeps the declarations through an update and a fork", ctx do
      assert {:ok, %{extensions: @extensions, setup: @setup}} =
               Revisions.update_station(ctx.owner, ctx.station, %{"job" => "Clerk"})

      {:ok, fork} = Revisions.fork_revision(ctx.owner, ctx.attrs["revision_id"])

      assert {:ok, %{data: [%{extensions: @extensions, setup: @setup}]}} =
               Revisions.list_stations(ctx.owner, fork.id, %{})
    end

    test "refuses them with an effective remote Profile until they are cleared", ctx do
      mixed = [profile("codex", true), profile("remote-acp", false)]

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, ctx.station, %{"profiles" => mixed})

      assert %{extensions: [_], setup: [_]} = errors_on(changeset)

      assert {:ok, %{extensions: extensions, setup: nil} = station} =
               Revisions.update_station(ctx.owner, ctx.station, %{
                 "profiles" => mixed,
                 "extensions" => %{},
                 "setup" => nil
               })

      assert extensions == %{}

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, station, %{"extensions" => %{}, "setup" => ""})

      assert %{extensions: [_], setup: [_]} = errors_on(changeset)
    end

    test "with invalid declarations returns an error", ctx do
      for {field, value} <- [
            {:extensions, nil},
            {:extensions, []},
            {:extensions, %{"invalid" => %{}}},
            {:extensions, %{"com.example.tickets" => []}},
            {:setup, "a\u0000b"},
            {:setup, 2}
          ] do
        assert {:error, changeset} =
                 Revisions.update_station(ctx.owner, ctx.station, %{to_string(field) => value})

        assert Map.has_key?(errors_on(changeset), field)
      end
    end
  end

  describe "list_extension_references/3" do
    test "lists each referenced Extension once, in pages", ctx do
      for {name, extensions} <- [
            {"zz", %{"com.example.a" => %{}}},
            {"aa", %{"com.example.z" => %{}, "com.example.tickets" => %{}}},
            {"backup", @extensions}
          ] do
        attrs = Map.put(%{ctx.attrs | "name" => name}, "extensions", extensions)
        {:ok, _} = Revisions.create_station(ctx.owner, attrs)
      end

      revision = ctx.attrs["revision_id"]

      assert {:ok,
              %{
                data: [%{identifier: "com.example.a", registered: false}],
                next_after: "com.example.a"
              }} = Revisions.list_extension_references(ctx.owner, revision, %{"limit" => "1"})

      assert {:ok,
              %{
                data: [
                  %{identifier: "com.example.tickets", registered: false},
                  %{identifier: "com.example.z", registered: false}
                ],
                next_after: nil
              }} =
               Revisions.list_extension_references(ctx.owner, revision, %{
                 "after" => "com.example.a"
               })
    end
  end

  describe "a frozen Revision" do
    setup ctx do
      second = %{"name" => "another", "url" => "https://example.test?first=1"}
      codex = Map.put(profile("codex", true), "harness_settings", %{"mode" => "agent"})
      attrs = Map.merge(ctx.attrs, %{"mcp_servers" => [@crm, second], "profiles" => [codex]})
      {:ok, station} = Revisions.create_station(ctx.owner, attrs)

      {:ok, _} =
        Repo.transact(fn ->
          Revisions.freeze_for_order(ctx.owner, ctx.floor, ctx.attrs["revision_id"])
        end)

      %{station: station, second: Map.put(second, "headers", %{})}
    end

    test "keeps its Stations unchanged", ctx do
      assert [@crm, ctx.second] == ctx.station.mcp_servers

      assert {:error, changeset} =
               Revisions.update_station(ctx.owner, ctx.station, %{"mcp_servers" => []})

      assert %{revision: ["is frozen"]} = errors_on(changeset)
    end

    test "gives a Station's MCP server by name", ctx do
      url = ctx.second["url"]

      assert {:ok, %{floor_id: floor, url: ^url, headers: %{}}} =
               Revisions.station_mcp_server(ctx.owner, ctx.station.id, "another")

      assert floor == ctx.floor

      assert {:error, :not_found} =
               Revisions.station_mcp_server(ctx.owner, ctx.station.id, "unknown")
    end

    test "forks into a copy with its own Stations and Station Groups", ctx do
      {:ok, fork} = Revisions.fork_revision(ctx.owner, ctx.attrs["revision_id"])
      {:ok, %{data: [copy]}} = Revisions.list_stations(ctx.owner, fork.id, %{})
      {:ok, %{data: [group]}} = Revisions.list_groups(ctx.owner, fork.id, %{})

      refute copy.id == ctx.station.id
      refute group.id == ctx.attrs["group_id"]
      assert group.root_station_id == copy.id
      assert copy.mcp_servers == ctx.station.mcp_servers
      assert [%{harness_settings: %{"mode" => "agent"}}] = copy.profiles

      assert {:ok, %{data: [%{name: "crm-token"}]}} =
               Revisions.list_secret_references(ctx.owner, fork.id, %{})
    end
  end

  describe "a Station with stored unsupported harness settings" do
    setup ctx do
      codex = Map.put(profile("codex", true), "harness_settings", %{"mode" => "agent"})
      {:ok, station} = Revisions.create_station(ctx.owner, %{ctx.attrs | "profiles" => [codex]})
      %{station: unsupported_settings_fixture(station.id), codex: codex}
    end

    test "cannot be read, forked or changed until its Profiles are replaced", ctx do
      revision = ctx.attrs["revision_id"]

      assert {:error, _} = Revisions.list_stations(ctx.owner, revision, %{})
      assert {:error, _} = Revisions.fork_revision(ctx.owner, revision)
      assert {:error, _} = Revisions.update_station(ctx.owner, ctx.station, %{"title" => "Sales"})

      assert {:ok, station} =
               Revisions.update_station(ctx.owner, ctx.station, %{"profiles" => [ctx.codex]})

      assert [%{harness_settings: %{"mode" => "agent"}}] = station.profiles
      assert {:ok, %{data: [_]}} = Revisions.list_stations(ctx.owner, revision, %{})
      assert {:ok, %{number: 2}} = Revisions.fork_revision(ctx.owner, revision)
    end
  end

  describe "list_secret_references/3" do
    test "lists each referenced secret once and whether the Floor has it", ctx do
      for name <- ["sales", "support"] do
        attrs = Map.put(%{ctx.attrs | "name" => name}, "mcp_servers", [@crm])
        {:ok, _} = Revisions.create_station(ctx.owner, attrs)
      end

      revision = ctx.attrs["revision_id"]

      assert {:ok, %{data: [%{name: "crm-token", set: false}], next_after: nil}} =
               Revisions.list_secret_references(ctx.owner, revision, %{"limit" => "1"})

      {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "crm-unused", "Bearer unused")
      {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor, "crm-token", "Bearer fixture")

      assert {:ok, %{data: [%{name: "crm-token", set: true}]}} =
               Revisions.list_secret_references(ctx.owner, revision, %{})

      {:ok, fork} = Revisions.fork_revision(ctx.owner, revision)

      assert {:ok, %{data: [%{name: "crm-token", set: true}]}} =
               Revisions.list_secret_references(ctx.owner, fork.id, %{})
    end
  end

  describe "get_station!/2" do
    test "refuses a Runner", ctx do
      {:ok, station} = Revisions.create_station(ctx.owner, ctx.attrs)
      runner = stranger_scope(Ids.new_work_item_id())

      error =
        assert_raise Bodyguard.NotAuthorizedError, fn ->
          Revisions.get_station!(runner, station.id)
        end

      assert error.reason == {:error, {:forbidden, "Only a user can read a Station."}}
    end
  end

  defp profile_errors(changeset) do
    Enum.flat_map(errors_on(changeset).profiles, fn
      %{harness_settings: messages} -> Enum.map(messages, &("harness_settings " <> &1))
      message -> [message]
    end)
  end

  defp profile(harness, recommended) do
    %{
      "name" => harness,
      "harness" => harness,
      "model" => "example",
      "when" => "By default",
      "recommended" => recommended
    }
  end
end
