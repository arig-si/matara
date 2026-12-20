defmodule Matara.Revisions.StationsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions

  @crm %{
    "name" => "crm",
    "url" => "http://host.docker.internal:8787/mcp",
    "headers" => %{"Authorization" => %{"secret" => "crm-token"}, "X-Tenant" => "acme"}
  }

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
