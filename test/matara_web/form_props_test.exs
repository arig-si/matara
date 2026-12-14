defmodule MataraWeb.FormPropsTest do
  use ExUnit.Case, async: true

  alias Ecto.Changeset
  alias Matara.Accounts.User
  alias MataraWeb.FormProps

  @user %User{email: "duck@pond.example", hashed_password: "hashed"}

  test "sends only the named fields of the struct behind the form" do
    form = @user |> Changeset.change() |> Phoenix.Component.to_form()

    assert FormProps.build(form, [:email], echo: [:email]) == %{
             values: %{email: "duck@pond.example"},
             errors: %{email: []}
           }
  end

  test "sends a value back only when asked to" do
    form = Phoenix.Component.to_form(%{"password" => "quack quack quack"}, as: :user)

    assert FormProps.build(form, [:password]).values == %{password: ""}
  end

  test "translates errors, and leaves them out until the form has an action" do
    changeset =
      @user
      |> Changeset.cast(%{"email" => "a@b"}, [:email])
      |> Changeset.validate_length(:email, min: 12)

    errors = fn changeset ->
      FormProps.build(Phoenix.Component.to_form(changeset), [:email]).errors
    end

    assert errors.(changeset) == %{email: []}

    assert errors.(Map.put(changeset, :action, :validate)) ==
             %{email: ["should be at least 12 character(s)"]}
  end
end
