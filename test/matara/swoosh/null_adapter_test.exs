defmodule Matara.Swoosh.NullAdapterTest do
  use ExUnit.Case, async: true

  import Swoosh.TestAssertions

  alias Matara.Mailer
  alias Matara.Swoosh.NullAdapter

  test "reports success and sends nothing" do
    email = Swoosh.Email.new(to: "quack@pond.example", from: "matara@pond.example")

    assert Mailer.deliver(email, adapter: NullAdapter) == {:ok, %{}}
    assert_no_email_sent()
  end
end
