defmodule Matara.Acceptance.AnswerAskTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures, only: [request: 4, user: 1, user_token: 1]

  alias Matara.Accounts
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  test "answering an Ask through REST returns it answered" do
    WorkSubscribers.start_named(Projections.Asks.projection())
    owner = user(:owner)
    id = owner |> Accounts.scope_for_user() |> work_order_fixture() |> ask_fixture()

    conn = request(user_token(owner).token, :put, "/asks/#{id}/answer", %{"answer" => "June 1."})

    assert %{"data" => %{"id" => ^id, "state" => "answered", "answered_at" => at}} =
             json_response(conn, 200)

    assert at
  end
end
