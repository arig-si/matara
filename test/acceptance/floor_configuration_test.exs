defmodule Matara.Acceptance.FloorConfigurationTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures, only: [owner_fixture: 0, request: 4, resource: 4]

  alias Matara.Accounts.Scope
  alias Matara.{Files, Floors}

  @tag :tmp_dir
  test "configures a Revision with a Skill, promotes it, and freezes it on submission", %{
    tmp_dir: tmp_dir
  } do
    {owner, token} = owner_fixture()
    scope = Scope.for_user(owner)

    assert %{"id" => floor, "default_revision_id" => initial} =
             resource(token, :post, "/floors", %{"name" => "Configuration Journey"})

    assert %{"id" => fork, "number" => 2, "frozen" => false} =
             resource(token, :post, "/revisions/#{initial}/fork", %{})

    assert token
           |> request(:patch, "/floors/#{floor}", %{"default_revision_id" => fork})
           |> json_response(409)

    assert %{"data" => [%{"id" => top, "root_station_id" => nil}]} =
             token |> request(:get, "/revisions/#{fork}/groups", %{}) |> json_response(200)

    archive = Path.join(tmp_dir, "playbook.tar.gz")

    :ok =
      :erl_tar.create(String.to_charlist(archive), [{~c"SKILL.md", "# Playbook"}], [:compressed])

    upload = %Plug.Upload{
      path: archive,
      filename: "playbook.tar.gz",
      content_type: "application/gzip"
    }

    on_exit(fn -> Files.remove_floor_files(Scope.system(), floor) end)

    assert {:ok, %{name: "playbook"}} = Floors.put_skill(scope, fork, "playbook", upload)

    assert %{"id" => station} =
             resource(token, :post, "/revisions/#{fork}/stations", %{
               "name" => "root",
               "group_id" => top,
               "skills" => ["playbook"],
               "profiles" => [
                 %{
                   "name" => "standard",
                   "model" => "sol",
                   "when" => "Normal work",
                   "harness" => "codex",
                   "recommended" => true
                 }
               ]
             })

    assert %{"data" => [%{"root_station_id" => ^station}]} =
             token |> request(:get, "/revisions/#{fork}/groups", %{}) |> json_response(200)

    assert token
           |> request(:delete, "/revisions/#{fork}/skills/playbook", %{})
           |> json_response(409)

    assert %{"default_revision_id" => ^fork} =
             resource(token, :patch, "/floors/#{floor}", %{"default_revision_id" => fork})

    assert %{"revision_id" => ^fork, "root_item_id" => root} =
             resource(token, :post, "/orders", %{
               "floor_id" => floor,
               "title" => "Build",
               "request" => "Build the release",
               "budget_nano" => 100
             })

    assert %{"station_id" => ^station, "profile" => "standard"} =
             resource(token, :get, "/items/#{root}", %{})

    assert token |> request(:delete, "/stations/#{station}", %{}) |> json_response(409)
  end
end
