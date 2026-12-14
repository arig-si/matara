<script lang="ts">
  import {
    BlockStack,
    Button,
    Card,
    Field,
    FieldError,
    FieldLabel,
    InlineStack,
    Input,
    Page,
    PageHeader,
    PasswordInput,
    Separator,
  } from '../../design-system'
  import { createForm, type FormProps } from '../shared/form.svelte'
  import HttpForm from '../shared/HttpForm.svelte'
  import { passwordErrors, type PasswordRules } from './passwordErrors'

  interface Props {
    currentEmail: string
    email: FormProps
    password: FormProps
    passwordRules: PasswordRules
    submitPassword: boolean
    onEmailChange: (values: Record<string, string>) => void
    onEmailSubmit: (values: Record<string, string>) => Promise<unknown>
    onPasswordSubmit: (values: Record<string, string>) => Promise<unknown>
  }

  let { currentEmail, email, password, passwordRules, submitPassword, onEmailChange, onEmailSubmit, onPasswordSubmit }: Props = $props()

  let changingEmail = $state(false)
  let savingPassword = $state(false)

  const emailForm = createForm(() => email, {
    onChange: (values) => onEmailChange(values),
    onSubmit: (values) => {
      changingEmail = true
      onEmailSubmit(values).finally(() => (changingEmail = false))
    },
  })

  const passwordForm = createForm(() => password, {
    check: (values) => passwordErrors(passwordRules, values),
    onSubmit: (values) => {
      savingPassword = true
      onPasswordSubmit(values).finally(() => (savingPassword = false))
    },
  })
</script>

<Page width="narrow">
  {#snippet header()}
    <PageHeader title="Account Settings" description="Manage your account email address and password settings" />
  {/snippet}

  <Card>
    <form id="email_form" onsubmit={emailForm.submit}>
      <BlockStack>
        <Field invalid={emailForm.error('email') ? true : undefined}>
          <FieldLabel>Email</FieldLabel>
          <Input
            type="email"
            name="user[email]"
            autocomplete="username"
            spellcheck="false"
            required
            value={emailForm.values.email}
            aria-invalid={emailForm.error('email') ? 'true' : undefined}
            oninput={(event) => emailForm.set('email', event.currentTarget.value)}
          />
          <FieldError match={!!emailForm.error('email')}>{emailForm.error('email')}</FieldError>
        </Field>
        <InlineStack>
          <Button type="submit" disabled={changingEmail}>{changingEmail ? 'Changing…' : 'Change Email'}</Button>
        </InlineStack>
      </BlockStack>
    </form>

    <Separator />

    <HttpForm id="password_form" action="/users/update-password" submitNow={submitPassword} onsubmit={passwordForm.submit}>
      <BlockStack>
        <input type="hidden" name="user[email]" value={currentEmail} />
        <Field invalid={passwordForm.error('password') ? true : undefined}>
          <FieldLabel>New password</FieldLabel>
          <PasswordInput
            name="user[password]"
            autocomplete="new-password"
            required
            value={passwordForm.values.password}
            invalid={!!passwordForm.error('password')}
            onValueChange={(value) => passwordForm.set('password', value)}
          />
          <FieldError match={!!passwordForm.error('password')}>{passwordForm.error('password')}</FieldError>
        </Field>
        <Field invalid={passwordForm.error('password_confirmation') ? true : undefined}>
          <FieldLabel>Confirm new password</FieldLabel>
          <PasswordInput
            name="user[password_confirmation]"
            autocomplete="new-password"
            value={passwordForm.values.password_confirmation}
            invalid={!!passwordForm.error('password_confirmation')}
            onValueChange={(value) => passwordForm.set('password_confirmation', value)}
          />
          <FieldError match={!!passwordForm.error('password_confirmation')}>{passwordForm.error('password_confirmation')}</FieldError>
        </Field>
        <InlineStack>
          <Button type="submit" disabled={savingPassword}>{savingPassword ? 'Saving…' : 'Save Password'}</Button>
        </InlineStack>
      </BlockStack>
    </HttpForm>
  </Card>
</Page>
