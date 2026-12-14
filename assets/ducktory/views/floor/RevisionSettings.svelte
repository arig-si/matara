<script lang="ts" module>
  export interface Settings {
    handoffRounds: number
    runtime: { key: string; value: string }[]
    loadOnStart: string[]
  }
</script>

<script lang="ts">
  import { Badge, CardSection, Fact, Facts, InlineStack, SecondaryText, Table, TableCell, TableRow } from '../../design-system'

  let { settings, frozen }: { settings: Settings; frozen: boolean } = $props()
</script>

<CardSection title="Settings">
  <Facts>
    <Fact label="State" value={frozen ? 'Frozen' : 'Editable'} note={frozen ? 'A Work Order uses it, so it cannot change.' : undefined} />
    <Fact label="Handoff rounds" value={String(settings.handoffRounds)} />
  </Facts>
</CardSection>

<CardSection title="Runtime">
  {#if settings.runtime.length}
    <Table label="Runtime settings" columns={[{ label: 'Setting' }, { label: 'Value' }]}>
      <tbody>
        {#each settings.runtime as setting (setting.key)}
          <TableRow>
            <TableCell>{setting.key}</TableCell>
            <TableCell class="wrap-anywhere">{setting.value}</TableCell>
          </TableRow>
        {/each}
      </tbody>
    </Table>
  {:else}
    <SecondaryText>No runtime settings.</SecondaryText>
  {/if}
</CardSection>

<CardSection title="Load on start">
  {#if settings.loadOnStart.length}
    <InlineStack gap="small">
      {#each settings.loadOnStart as name (name)}
        <Badge variant="outline">{name}</Badge>
      {/each}
    </InlineStack>
  {:else}
    <SecondaryText>Nothing is loaded on start.</SecondaryText>
  {/if}
</CardSection>
