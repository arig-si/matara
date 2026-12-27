defmodule ACP2.PromptResponseTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.PromptResponse

  test "needs the ID of the inserted message" do
    changeset = PromptResponse.changeset(%PromptResponse{}, %{"message_id" => "msg_user_8f7a1"})

    assert %PromptResponse{message_id: "msg_user_8f7a1"} = apply_changes(changeset)
    refute PromptResponse.changeset(%PromptResponse{}, %{}).valid?
  end
end
