<script lang="ts" module>
  export interface FloorSummaryProps {
    name: string
    defaultRevision: number
    revisions: number
    stations: number
    open: number
    needsYou: number
    editable: boolean
    todayHref: string
  }

  export interface FloorEdit {
    floorName: string
    name: string
    revisionId: string
    revisions: { value: string; label: string }[]
    nameError: string | null
    revisionError: string | null
    error: string | null
    confirming: boolean
  }

  export interface FloorValues {
    name: string
    default_revision_id: string
  }
</script>

<script lang="ts">
  import { untrack } from 'svelte'
  import {
    Breadcrumb,
    Button,
    Card,
    Fact,
    Facts,
    Field,
    FieldError,
    FieldLabel,
    FormDialog,
    Input,
    Page,
    PageHeader,
    Select,
  } from '../../design-system'
  import { navigate } from '../shared/links'
  import NotYet from '../shared/NotYet.svelte'
  import RevisionCard, { type RevisionCardProps } from './RevisionCard.svelte'
  import StationDrawer, { type Station } from './StationDrawer.svelte'

  interface Props {
    floor: FloorSummaryProps
    revision: RevisionCardProps
    station: Station | null
    edit: FloorEdit | null
    onMoreRevisions: () => void
    onCloseStation: () => void
    onEdit: () => void
    onClose: () => void
    onChange: (values: FloorValues) => void
    onSave: (values: FloorValues) => Promise<unknown>
    onAskDelete: () => void
    onKeep: () => void
    onDelete: () => Promise<unknown>
  }

  let { floor, revision, station, edit, onMoreRevisions, onCloseStation, onEdit, onClose, onChange, onSave, onAskDelete, onKeep, onDelete }: Props = $props()

  let name = $state('')
  let revisionId = $state<string | null>(null)
  const editing = $derived(edit !== null)

  $effect.pre(() => {
    if (!editing) return
    untrack(() => {
      name = edit!.name
      revisionId = edit!.revisionId
    })
  })

  const values = (): FloorValues => ({ name, default_revision_id: revisionId ?? '' })

  const changed = () => {
    if (edit?.nameError || edit?.revisionError || edit?.error) onChange(values())
  }
</script>

<Page>
  {#snippet header()}
    <PageHeader title={floor.name} description="Default Revision {floor.defaultRevision}">
      {#snippet above()}
        <Breadcrumb items={[{ label: 'Floors', link: navigate('/dev/floors') }, { label: floor.name }]} />
      {/snippet}
      {#snippet actions()}
        {#if floor.editable}<Button variant="outline" size="sm" onclick={onEdit}>Edit</Button>{/if}
      {/snippet}
    </PageHeader>
  {/snippet}

  <Card>
    <Facts>
      <Fact label="Revisions" value={String(floor.revisions)} />
      <Fact label="Stations in the default Revision" value={String(floor.stations)} />
      <Fact label="Open Work Orders" value={String(floor.open)} note={floor.needsYou > 0 ? `${floor.needsYou} need you` : undefined} flagged={floor.needsYou > 0} />
    </Facts>
  </Card>

  <RevisionCard {revision} openStationId={station?.id ?? null} onMore={onMoreRevisions} />

  <NotYet missing="the settings, skills and references of Revision {revision.number}" href={floor.todayHref} />
</Page>

<StationDrawer {station} onClose={onCloseStation} />

{#snippet deleteQuestion()}Delete the Floor <strong>{edit?.floorName}</strong>? This cannot be undone.{/snippet}

{#snippet deleteFloor()}
  <Button variant="destructive-secondary" onclick={onAskDelete}>Delete Floor…</Button>
{/snippet}

<FormDialog
  open={editing}
  secondaryAction={edit && !edit.confirming ? deleteFloor : undefined}
  description={edit?.confirming ? deleteQuestion : undefined}
  title={edit?.confirming ? 'Delete Floor' : 'Edit Floor'}
  error={edit?.error}
  submitLabel={edit?.confirming ? 'Delete Floor' : 'Save'}
  submitVariant={edit?.confirming ? 'destructive' : 'primary'}
  cancelLabel={edit?.confirming ? 'Keep Floor' : 'Cancel'}
  onSubmit={() => (edit?.confirming ? onDelete() : onSave(values()))}
  {onClose}
  onCancel={edit?.confirming ? onKeep : onClose}
>
  {#if edit && !edit.confirming}
    <Field invalid={edit.nameError ? true : undefined}>
      <FieldLabel>Name</FieldLabel>
      <Input bind:value={name} aria-invalid={edit.nameError ? 'true' : undefined} oninput={changed} />
      <FieldError match={!!edit.nameError}>{edit.nameError}</FieldError>
    </Field>
    <Field invalid={edit.revisionError ? true : undefined}>
      <FieldLabel>Default Revision</FieldLabel>
      <Select bind:value={revisionId} items={edit.revisions} onValueChange={(next) => { revisionId = next as string; changed() }} />
      <FieldError match={!!edit.revisionError}>{edit.revisionError}</FieldError>
    </Field>
  {/if}

</FormDialog>
