<script lang="ts" module>
  import type { Moment } from '../../design-system'

  export interface OrderSummaryProps {
    title: string
    floor: { name: string; href: string }
    submission: string
    submitted: Moment
    step: { current: string; next: string | null; number: number | null; total: number | null }
    state: { label: string; duration: string | null; ended: Moment | null; note: string | null }
    spent: string
    budget: string
    percentSpent: number
    overBudget: boolean
    items: { done: number; total: number; now: string | null }
    actionable: boolean
    todayHref: string
  }
</script>

<script lang="ts">
  import {
    Breadcrumb,
    Button,
    Card,
    Fact,
    Facts,
    Field,
    FieldDescription,
    FieldError,
    FieldLabel,
    FormDialog,
    Input,
    Page,
    PageHeader,
    Progress,
    StepLine,
    Textarea,
    Timestamp,
  } from '../../design-system'
  import { navigate } from '../shared/links'
  import NotYet from '../shared/NotYet.svelte'

  interface Props {
    order: OrderSummaryProps
    dialog: 'cancel' | 'budget' | null
    error: string | null
    onOpenDialog: (dialog: 'cancel' | 'budget') => void
    onCloseDialog: () => void
    onClearError: () => void
    onCancelOrder: (reason: string) => Promise<unknown>
    onChangeBudget: (budget: string) => Promise<unknown>
  }

  let { order, dialog, error, onOpenDialog, onCloseDialog, onClearError, onCancelOrder, onChangeBudget }: Props = $props()

  let reason = $state('')
  let budget = $state('')

  function open(next: 'cancel' | 'budget') {
    reason = ''
    budget = ''
    onOpenDialog(next)
  }

  const clear = () => {
    if (error) onClearError()
  }
</script>

<Page>
  {#snippet header()}
    <PageHeader title={order.title}>
      {#snippet above()}
        <Breadcrumb items={[{ label: 'Work Orders', link: navigate('/dev/orders') }, { label: order.title }]} />
      {/snippet}
      {#snippet actions()}
        {#if order.actionable}
          <Button variant="outline" size="sm" onclick={() => open('cancel')}>Cancel Work Order</Button>
          <Button variant="outline" size="sm" onclick={() => open('budget')}>Change budget</Button>
        {/if}
      {/snippet}
    </PageHeader>
  {/snippet}

  <Card class="wrap-anywhere">
    <p class="text-sm text-muted-foreground">
      <a {...navigate(order.floor.href)} class="font-semibold underline decoration-brand decoration-2 underline-offset-4">{order.floor.name}</a>
      · {order.submission}, <Timestamp {...order.submitted} />
    </p>
    <StepLine label="Progress of this Work Order" {...order.step} next={order.step.next ?? undefined} number={order.step.number ?? undefined} total={order.step.total ?? undefined} />
    <Facts>
      {#snippet endedAt()}
        {#if order.state.ended}<Timestamp {...order.state.ended} />{/if}
      {/snippet}
      <Fact label={order.state.label} value={order.state.duration ?? endedAt} note={order.state.note ?? undefined} />
      <Fact label="Spent" value="{order.spent} of {order.budget}" note={order.overBudget ? 'Over budget' : undefined} flagged={order.overBudget} class="min-w-44">
        <Progress label="Budget spent" value={order.percentSpent} valueText="{order.spent} of {order.budget}" tone={order.overBudget ? 'warning' : 'brand'} />
      </Fact>
      <Fact label="Work Items" value="{order.items.done} of {order.items.total} done" note={order.items.now ? `Now: ${order.items.now}` : undefined} />
    </Facts>
  </Card>

  <NotYet missing="what needs you, the outcome, the request and the timeline" href={order.todayHref} />
</Page>

<FormDialog
  open={dialog === 'cancel'}
  title="Cancel this Work Order?"
  {error}
  submitLabel="Cancel the Work Order"
  submitVariant="destructive"
  cancelLabel="Keep it"
  onSubmit={() => onCancelOrder(reason)}
  onClose={onCloseDialog}
>
  <p class="text-[0.9375rem]">Work stops and the Work Order ends as cancelled. This cannot be undone.</p>
  <Field>
    <FieldLabel>Reason (optional)</FieldLabel>
    <Textarea bind:value={reason} oninput={clear} />
  </Field>
</FormDialog>

<FormDialog
  open={dialog === 'budget'}
  title="Change the budget"
  submitLabel="Change budget"
  cancelLabel="Keep it"
  onSubmit={() => onChangeBudget(budget)}
  onClose={onCloseDialog}
>
  <Field invalid={error ? true : undefined}>
    <FieldLabel>New budget</FieldLabel>
    <Input bind:value={budget} inputmode="decimal" aria-invalid={error ? 'true' : undefined} oninput={clear} />
    <FieldDescription>{order.spent} spent of a {order.budget} budget.</FieldDescription>
    <FieldError match={!!error}>{error}</FieldError>
  </Field>
</FormDialog>
