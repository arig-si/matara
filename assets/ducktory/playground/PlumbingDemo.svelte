<script lang="ts">
  import { Button, Drawer, Field, FieldError, FieldLabel, Input, PasswordInput, Prose } from '../design-system'
  import { createForm, type FormProps } from '../views/shared/form.svelte'
  import HttpForm from '../views/shared/HttpForm.svelte'
  import { patch } from '../views/shared/links'
  import Panel from './Panel.svelte'

  interface Props {
    form: FormProps
    submitNow: boolean
    items: { id: string; name: string; notes: string }[]
    selected: { id: string; name: string; notesHtml: string } | null
    onValidate: (values: Record<string, string>) => void
    onSubmit: (values: Record<string, string>) => void
    onFlash: (kind: string) => void
    onClose: () => void
  }

  let { form, submitNow, items, selected, onValidate, onSubmit, onFlash, onClose }: Props = $props()

  const signup = createForm(() => form, { onChange: onValidate, onSubmit })
</script>

<div class="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-2">
  <Panel label="Form: validated here, then posted">
    <HttpForm action="/dev/playground/submissions" {submitNow} onsubmit={signup.submit} class="flex flex-col gap-4">
      <Field invalid={signup.error('email') ? true : undefined}>
        <FieldLabel>Email</FieldLabel>
        <Input name="pond[email]" type="email" autocomplete="off" value={signup.values.email} oninput={(e) => signup.set('email', e.currentTarget.value)} />
        <FieldError match={!!signup.error('email')}>{signup.error('email')}</FieldError>
      </Field>
      <Field invalid={signup.error('password') ? true : undefined}>
        <FieldLabel>Password</FieldLabel>
        <PasswordInput name="pond[password]" autocomplete="new-password" invalid={!!signup.error('password')} onValueChange={(v) => signup.set('password', v)} />
        <FieldError match={!!signup.error('password')}>{signup.error('password')}</FieldError>
      </Field>
      <Button type="submit" class="self-start">Save</Button>
    </HttpForm>
  </Panel>

  <Panel label="Flash and requests">
    <div class="flex flex-wrap items-center gap-3">
      <Button variant="outline" onclick={() => onFlash('info')}>Flash info</Button>
      <Button variant="outline" onclick={() => onFlash('error')}>Flash error</Button>
      <HttpForm action="/dev/playground/submissions" method="delete">
        <Button type="submit" variant="destructive">Send DELETE</Button>
      </HttpForm>
    </div>
  </Panel>

  <Panel label="Drawer driven by the URL" class="lg:col-span-2">
    <ul class="flex flex-col gap-2">
      {#each items as item (item.id)}
        <li>
          <a {...patch(`/dev/playground?tab=plumbing&item=${item.id}`)} class="font-semibold underline decoration-brand decoration-2 underline-offset-4">{item.name}</a>
        </li>
      {/each}
    </ul>
  </Panel>
</div>

<Drawer open={selected !== null} title={selected?.name ?? ''} {onClose}>
  {#if selected}<Prose html={selected.notesHtml} />{/if}
</Drawer>
