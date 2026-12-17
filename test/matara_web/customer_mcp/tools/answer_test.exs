defmodule MataraWeb.CustomerMcp.Tools.AnswerTest do
  use MataraWeb.CustomerMcpCase, async: false

  alias Matara.Work.Projections
  alias Matara.WorkSubscribers
  alias MataraWeb.CustomerMcp.Tools.Answer

  setup do
    WorkSubscribers.start_named(Projections.Asks.projection())
    submitter = user(:member)
    %{submitter: submitter, ask_id: submitter |> work_order_fixture() |> ask_fixture()}
  end

  test "answers the Ask and returns the receipt", %{submitter: submitter, ask_id: ask_id} do
    assert {:ok, receipt} =
             call_tool(Answer, submitter, %{"ask_id" => ask_id, "answer" => "The latest."})

    assert {:ok, _, 0} = DateTime.from_iso8601(receipt["answered_at"])

    assert Map.delete(receipt, "answered_at") == %{
             "ask_id" => ask_id,
             "state" => "answered",
             "answer" => "The latest.",
             "answered_by" => %{"kind" => "user", "id" => submitter.subject_id}
           }
  end

  test "uses the User's current role", %{ask_id: ask_id} do
    owner = user(:owner)
    owner.user |> change(role: :member) |> Repo.update!()

    assert {:error, %{"code" => "forbidden"}} =
             call_tool(Answer, owner, %{"ask_id" => ask_id, "answer" => "The latest."})
  end

  test "refuses an empty answer", %{submitter: submitter, ask_id: ask_id} do
    assert {:error, %{"code" => "invalid_input", "fields" => %{"answer" => ["can't be blank"]}}} =
             call_tool(Answer, submitter, %{"ask_id" => ask_id, "answer" => ""})
  end
end
