defmodule MataraWeb.FormPropsTest do
  use ExUnit.Case, async: true

  alias Matara.Accounts.User
  alias MataraWeb.FormProps

  test "sends only the named fields of the struct behind the form" do
    form =
      %User{email: "duck@pond.example", hashed_password: "hashed"}
      |> Ecto.Changeset.change()
      |> Phoenix.Component.to_form()

    assert FormProps.build(form, [:email]) == %{
             name: "user",
             values: %{email: "duck@pond.example"},
             errors: %{email: []}
           }
  end
end
