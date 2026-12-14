<script lang="ts" module>
  export interface Station {
    id: string
    name: string
    title: string | null
    job: string | null
    root: boolean
    group: string
    profiles: { name: string; harness: string; model: string }[]
    skills: string[]
  }
</script>

<script lang="ts">
  import { Badge, BlockStack, Card, CardSection, Fact, Facts, InlineStack, SecondaryText, SectionHeading } from '../../design-system'

  let { station }: { station: Station } = $props()
</script>

<BlockStack gap="large" class="wrap-anywhere">
  <BlockStack gap="tight" align="start">
    <SectionHeading>{station.title ?? station.name}</SectionHeading>
    {#if station.title}<SecondaryText>{station.name}</SecondaryText>{/if}
    {#if station.root}<Badge variant="outline">Root of its group</Badge>{/if}
  </BlockStack>

  <CardSection title="Group"><p>{station.group}</p></CardSection>

  {#if station.job}
    <CardSection title="Job"><p class="whitespace-pre-line">{station.job}</p></CardSection>
  {/if}

  {#if station.profiles.length}
    <CardSection title="Profiles">
      {#each station.profiles as profile (profile.name)}
        <Card title={profile.name}>
          <Facts>
            <Fact label="Harness" value={profile.harness} />
            <Fact label="Model" value={profile.model} />
          </Facts>
        </Card>
      {/each}
    </CardSection>
  {/if}

  {#if station.skills.length}
    <CardSection title="Skills">
      <InlineStack gap="small">
        {#each station.skills as skill (skill)}
          <Badge variant="outline">{skill}</Badge>
        {/each}
      </InlineStack>
    </CardSection>
  {/if}
</BlockStack>
