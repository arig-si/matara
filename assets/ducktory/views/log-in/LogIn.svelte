<script lang="ts">
  import {
    Alert,
    BlockStack,
    Button,
    Card,
    Field,
    FieldLabel,
    Input,
    Link,
    Page,
    PageHeader,
    PasswordInput,
    SecondaryText,
    Separator,
  } from '../../design-system'
  import HttpForm from '../shared/HttpForm.svelte'
  import { focusWhenEnabled } from './focus'

  interface Props {
    email: string
    signedIn: boolean
    mailbox: boolean
    onSendLink: (email: string) => void
  }

  let { email, signedIn, mailbox, onSendLink }: Props = $props()

  function sendLink(event: SubmitEvent) {
    event.preventDefault()
    onSendLink(String(new FormData(event.currentTarget as HTMLFormElement).get('user[email]') ?? ''))
  }
</script>

<Page>
  <Card class="mx-auto w-full max-w-sm">
    <div class="text-center">
      <PageHeader
        title="Log in"
        description={signedIn ? 'You need to reauthenticate to perform sensitive actions on your account.' : undefined}
      />
    </div>

    <HttpForm action="/users/log-in" id="login_form_password" {@attach focusWhenEnabled}>
      <BlockStack>
        <Field>
          <FieldLabel>Email</FieldLabel>
          <Input type="email" name="user[email]" defaultValue={email} readonly={signedIn} autocomplete="username" spellcheck="false" required autofocus />
        </Field>
        <Field>
          <FieldLabel>Password</FieldLabel>
          <PasswordInput name="user[password]" autocomplete="current-password" required />
        </Field>
        <Button type="submit" name="user[remember_me]" value="true" class="w-full">
          Log in and stay logged in <span aria-hidden="true">→</span>
        </Button>
        <Button type="submit" variant="outline" class="w-full">Log in only this time</Button>
      </BlockStack>
    </HttpForm>

    <div class="flex items-center gap-medium">
      <Separator class="flex-1" />
      <SecondaryText>or</SecondaryText>
      <Separator class="flex-1" />
    </div>

    <form id="login_form_magic" onsubmit={sendLink}>
      <BlockStack>
        <Field>
          <FieldLabel>Email</FieldLabel>
          <Input type="email" name="user[email]" defaultValue={email} readonly={signedIn} autocomplete="username" spellcheck="false" required />
        </Field>
        <Button type="submit" class="w-full">Log in with email <span aria-hidden="true">→</span></Button>
      </BlockStack>
    </form>

    {#if mailbox}
      <Alert title="Development mailbox">
        <Link href="/dev/mailbox">View sign-in emails</Link>
      </Alert>
    {/if}
  </Card>
</Page>
