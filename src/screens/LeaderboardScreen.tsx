import { useMemo, useState } from 'react'
import { device } from '@hanskristoffer/nitro-device'
import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { BarChartView, SegmentedControlView } from '@hanskristoffer/nitro-ui'
import { Display, modeArt } from '~/components/Arcade'
import cup from '~/assets/cup.png'
import confetti from '~/assets/confetti.png'
import { Image, ScrollView, Text, View } from '@nucss/nitro-ui'
import { ActionButton } from '~/components/ActionButton'
import { PlayerBadge } from '~/components/PlayerBadge'
import { getPlayerDisplay } from '~/darts/playerStorage'
import { buildBarChartJson, computeLeaderboard, computePlayerDetail } from '~/darts/stats'
import type { CompletedMatchRecord, GameMode, Player, StatsTimeframe } from '~/darts/types'

const TIMEFRAME_LABELS = ['This Week', 'This Month', 'All Time']
const TIMEFRAME_KEYS: readonly StatsTimeframe[] = ['week', 'month', 'all']

const MODE_LABELS: Record<GameMode, string> = {
  x01: 'X01',
  cricket: 'Cricket',
  around_the_clock: 'Clock',
  shanghai: 'Shanghai',
  killer: 'Killer',
  count_up: 'Count Up',
}

export interface LeaderboardScreenProps {
  players: readonly Player[]
  matches: readonly CompletedMatchRecord[]
  onStartNewGame: () => void
}

function StatTile({
  label,
  value,
  sub,
  tone = 'default',
}: {
  label: string
  value: string
  sub?: string
  tone?: 'default' | 'gold' | 'emerald' | 'cyan'
}) {
  const valClass =
    tone === 'gold'
      ? 'text-gold'
      : tone === 'emerald'
        ? 'text-success'
        : tone === 'cyan'
          ? 'text-accent'
          : 'text-foreground'

  return (
    <View className="flex flex-col flex-1 min-w-0 rounded-xl bg-surface-secondary p-3 gap-0.5">
      <Text numberOfLines={1} className="text-muted text-xs">
        {label}
      </Text>
      <Text numberOfLines={1} className={cn('text-[25px] display-type', valClass)}>
        {value}
      </Text>
      {sub ? (
        <Text numberOfLines={1} className="text-muted text-xs">
          {sub}
        </Text>
      ) : null}
    </View>
  )
}

function formatShortDate(iso: string): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  const days = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
  const hh = String(d.getHours()).padStart(2, '0')
  const mm = String(d.getMinutes()).padStart(2, '0')
  return `${days[d.getDay()]} ${hh}:${mm}`
}

export function LeaderboardScreen({ players, matches, onStartNewGame }: LeaderboardScreenProps) {
  const [timeframeIndex, setTimeframeIndex] = useState<number>(0)
  const [selectedPlayerId, setSelectedPlayerId] = useState<string | null>(null)
  const [chartMetric, setChartMetric] = useState<'avg' | 'wins'>('avg')
  const [selectedBarIndex, setSelectedBarIndex] = useState<number>(-1)

  const timeframe = TIMEFRAME_KEYS[timeframeIndex] ?? 'week'

  const playerMap = useMemo(() => {
    const map = new Map<string, Player>()
    for (const p of players) map.set(p.id, p)
    return map
  }, [players])

  const { entries, pulse } = useMemo(
    () => computeLeaderboard(players, matches, timeframe),
    [players, matches, timeframe]
  )

  const effectiveSelectedId =
    selectedPlayerId && playerMap.has(selectedPlayerId)
      ? selectedPlayerId
      : (entries[0]?.playerId ?? null)

  const detail = useMemo(
    () =>
      effectiveSelectedId ? computePlayerDetail(effectiveSelectedId, players, matches, timeframe) : null,
    [effectiveSelectedId, players, matches, timeframe]
  )

  const selectedPlayer = effectiveSelectedId ? (playerMap.get(effectiveSelectedId) ?? null) : null

  const chartJson = useMemo(() => {
    if (!detail) return ''
    return buildBarChartJson(
      detail.progressBuckets,
      chartMetric,
      chartMetric === 'avg' ? '#ffdc37' : '#44ebbd'
    )
  }, [detail, chartMetric])

  const leader = pulse.leaderOfPeriod
  const champion = leader && playerMap.get(leader.playerId)
  const activeBucket =
    detail && selectedBarIndex >= 0 && selectedBarIndex < detail.progressBuckets.length
      ? detail.progressBuckets[selectedBarIndex]!
      : null

  return (
    <View className="flex flex-col flex-1 min-h-0 bg-background">
      {/* Header + Timeframe Segmented Control */}
      <View className="flex flex-row items-center justify-between px-5 py-3 border-b border-border bg-surface gap-4">
        <Display className="text-[36px]">OFFICE LEAGUE</Display>
        <View className="w-[310px]">
          <SegmentedControlView
            labels={TIMEFRAME_LABELS}
            selectedIndex={timeframeIndex}
            appearance="dark"
            trackColor="#100e22"
            selectedColor="#ffdc37"
            textColor="#100e22"
            mutedColor="#bab5d2"
            fontSize={13}
            layout={{ height: 36 }}
            onSelectionChange={(idx) => {
              device.selection()
              setTimeframeIndex(idx)
              setSelectedBarIndex(-1)
            }}
          />
        </View>
      </View>

      {players.length === 0 ? (
        <View className="flex flex-col flex-1 items-center justify-center p-8 gap-3">
          <Image image={cup} layout={{ width: 130, height: 130 }} />
          <Text className="text-foreground text-xl font-bold">No stats on the board yet</Text>
          <Text className="text-muted text-sm text-center">
            Add your office players and finish your first match to start tracking weekly rankings, 3-dart
            averages, and rivalries.
          </Text>
          <ActionButton
            label="Start First Match"
            icon="play.fill"
            variant="primary"
            size="lg"
            onPress={onStartNewGame}
          />
        </View>
      ) : (
        <View className="flex flex-1 flex-row min-h-0">
          {/* LEFT: Office Pulse + Ranked Leaderboard */}
          <View className="flex flex-col flex-1 min-w-0 p-5 gap-4">
            <View className="relative overflow-hidden flex flex-row items-center bg-arena rounded-3xl px-5 py-4 gap-4">
              <View className="absolute right-0 top-0 h-full w-[30%] overflow-hidden">
                <Image
                  image={confetti}
                  className="absolute right-0 top-0 h-full w-[300%]"
                  resizeMode="stretch"
                />
              </View>
              <Image image={cup} layout={{ width: 88, height: 88 }} />
              <View className="flex w-[54%] min-w-0 flex-col gap-1">
                <Text className="text-gold text-sm font-bold">
                  {timeframe === 'week'
                    ? 'WEEKLY LEADER'
                    : timeframe === 'month'
                      ? 'MONTHLY LEADER'
                      : 'ALL-TIME LEADER'}
                </Text>
                <Display className="text-[34px]">
                  {champion ? getPlayerDisplay(champion).primary : 'UP FOR GRABS'}
                </Display>
                <Text className="text-foreground text-sm font-semibold">
                  {leader
                    ? `${leader.wins} ${leader.wins === 1 ? 'win' : 'wins'}   ·   ${leader.winRate}% win rate   ·   ${leader.rating} Elo`
                    : 'Finish a match to take the lead.'}
                </Text>
              </View>
            </View>
            <View className="flex flex-row gap-3">
              <StatTile
                label="Best 3-dart avg"
                tone="emerald"
                value={pulse.hottestAverage?.threeDartAvg.toFixed(1) ?? '—'}
                sub={
                  pulse.hottestAverage
                    ? getPlayerDisplay(playerMap.get(pulse.hottestAverage.playerId)!).primary
                    : undefined
                }
              />
              <StatTile
                label="Highest turn"
                tone="gold"
                value={String(pulse.highestVisitRecord?.score ?? '—')}
                sub={
                  pulse.highestVisitRecord
                    ? getPlayerDisplay(playerMap.get(pulse.highestVisitRecord.playerId)!).primary
                    : undefined
                }
              />
              <StatTile
                label="Matches"
                value={String(pulse.totalMatches)}
                sub={`${pulse.totalDarts} darts thrown`}
              />
            </View>

            {/* Leaderboard List */}
            <ScrollView className="flex-1 min-h-0 h-0" showsVerticalScrollIndicator={false}>
              <View className="flex flex-col gap-2 pb-6">
                {entries.map((entry) => {
                  const pl = playerMap.get(entry.playerId)
                  if (!pl) return null
                  const selected = entry.playerId === effectiveSelectedId
                  const rankColor =
                    entry.rank === 1
                      ? 'text-gold'
                      : entry.rank === 2
                        ? 'text-foreground'
                        : entry.rank === 3
                          ? 'text-warning'
                          : 'text-muted'

                  return (
                    <Pressable
                      key={entry.playerId}
                      onPress={() => {
                        device.selection()
                        setSelectedPlayerId(entry.playerId)
                        setSelectedBarIndex(-1)
                      }}
                      className={cn(
                        'flex btn-press flex-row items-center justify-between rounded-2xl border px-3 py-3 gap-2',
                        selected ? 'bg-gold-soft border-gold' : 'bg-surface border-border'
                      )}
                    >
                      <View className="flex flex-row items-center gap-2 flex-1 min-w-0">
                        <Text
                          numberOfLines={1}
                          className={cn('text-[24px] display-type w-8', rankColor)}
                        >
                          {entry.matchesPlayed ? String(entry.rank).padStart(2, '0') : '–'}
                        </Text>
                        <PlayerBadge player={pl} size="md" highlight={selected} className="flex-1" />
                        {entry.currentStreak >= 2 ? (
                          <View className="flex flex-row items-center gap-1 rounded-lg bg-danger-soft border border-danger px-2 py-0.5">
                            <Image image={modeArt.count_up} layout={{ width: 16, height: 16 }} />
                            <Text numberOfLines={1} className="text-danger text-xs font-bold font-mono">
                              {entry.currentStreak}
                            </Text>
                          </View>
                        ) : null}
                      </View>

                      <View className="flex flex-row items-center gap-2">
                        <View className="flex flex-col items-end w-[46px]">
                          <Text numberOfLines={1} className="text-muted text-xs">
                            Wins
                          </Text>
                          <Text
                            numberOfLines={1}
                            className="text-foreground text-sm font-bold font-mono"
                          >
                            {entry.wins}/{entry.matchesPlayed}
                          </Text>
                        </View>

                        <View className="flex flex-col items-end w-[55px]">
                          <Text numberOfLines={1} className="text-muted text-xs">
                            3DA
                          </Text>
                          <View className="flex flex-row items-center gap-1">
                            <Text
                              numberOfLines={1}
                              className="text-foreground text-sm font-bold font-mono"
                            >
                              {entry.threeDartAvg.toFixed(1)}
                            </Text>
                            {entry.avgDeltaWeek !== null && entry.avgDeltaWeek !== 0 ? (
                              <Text
                                numberOfLines={1}
                                className={cn(
                                  'text-xs font-mono font-bold',
                                  entry.avgDeltaWeek > 0 ? 'text-success' : 'text-danger'
                                )}
                              >
                                {entry.avgDeltaWeek > 0 ? '↑' : '↓'}
                              </Text>
                            ) : null}
                          </View>
                        </View>

                        <View className="flex flex-col items-end w-[46px]">
                          <Text numberOfLines={1} className="text-muted text-xs">
                            ELO
                          </Text>
                          <Text numberOfLines={1} className="text-gold text-sm font-bold font-mono">
                            {entry.rating}
                          </Text>
                        </View>
                      </View>
                    </Pressable>
                  )
                })}
              </View>
            </ScrollView>
          </View>

          {/* RIGHT: Selected Player Deep Progress & Stats */}
          <View className="flex flex-col w-[390px] border-l border-border bg-surface">
            <ScrollView className="flex-1 min-h-0 h-0" showsVerticalScrollIndicator={false}>
              {detail && selectedPlayer ? (
                <View className="flex flex-col p-5 gap-4 pb-8">
                  {/* Player Header */}
                  <View className="flex flex-row items-center justify-between gap-2">
                    <PlayerBadge player={selectedPlayer} size="lg" highlight className="flex-1" />
                    <View className="flex flex-col items-end">
                      <Text numberOfLines={1} className="text-gold text-lg font-bold font-mono">
                        ELO {detail.entry.rating}
                      </Text>
                      <Text
                        numberOfLines={1}
                        className={cn(
                          'text-xs font-mono font-semibold',
                          detail.entry.ratingDeltaWeek > 0
                            ? 'text-success'
                            : detail.entry.ratingDeltaWeek < 0
                              ? 'text-danger'
                              : 'text-muted'
                        )}
                      >
                        {detail.entry.ratingDeltaWeek > 0
                          ? `+${detail.entry.ratingDeltaWeek} this week`
                          : detail.entry.ratingDeltaWeek < 0
                            ? `${detail.entry.ratingDeltaWeek} this week`
                            : 'Even this week'}
                      </Text>
                    </View>
                  </View>

                  <View className="flex flex-row gap-2">
                    {[
                      { label: 'First win', earned: detail.entry.wins > 0, image: cup },
                      { label: '100+ turn', earned: detail.entry.bestVisit >= 100, image: modeArt.x01 },
                      {
                        label: '3 straight wins',
                        earned: detail.entry.bestStreak >= 3,
                        image: modeArt.count_up,
                      },
                    ].map(({ label, earned, image }) => (
                      <View
                        key={label}
                        className={cn(
                          'flex flex-col flex-1 items-center rounded-xl py-2 gap-1',
                          earned ? 'bg-surface-elevated' : 'bg-background'
                        )}
                      >
                        <Image
                          image={image}
                          className={earned ? 'score-pop' : 'opacity-30'}
                          layout={{ width: 38, height: 38 }}
                        />
                        <Text
                          numberOfLines={1}
                          className={cn('text-xs font-bold', earned ? 'text-gold' : 'text-muted')}
                        >
                          {earned ? `✓ ${label}` : label}
                        </Text>
                      </View>
                    ))}
                  </View>

                  {/* Native BarChartView: Progress Trend */}
                  <View className="flex flex-col rounded-2xl bg-background p-3.5 gap-2.5">
                    <View className="flex flex-row items-center justify-between">
                      <View>
                        <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                          {timeframe === 'week' ? 'This Week (Mon–Sun)' : '6-Week Progress'}
                        </Text>
                        <Text numberOfLines={1} className="text-foreground text-xs font-mono">
                          {activeBucket
                            ? `${activeBucket.label}: ${activeBucket.avg.toFixed(1)} avg · ${activeBucket.wins}W / ${activeBucket.matches}G`
                            : 'Tap bars to inspect'}
                        </Text>
                      </View>
                      <View className="flex flex-row gap-1">
                        <Pressable
                          onPress={() => {
                            device.selection()
                            setChartMetric('avg')
                          }}
                          className={cn(
                            'btn-press rounded-lg px-2.5 py-1 border',
                            chartMetric === 'avg'
                              ? 'bg-gold-soft border-gold'
                              : 'bg-surface border-border'
                          )}
                        >
                          <Text
                            numberOfLines={1}
                            className={cn(
                              'text-xs font-bold',
                              chartMetric === 'avg' ? 'text-gold' : 'text-muted'
                            )}
                          >
                            3DA
                          </Text>
                        </Pressable>
                        <Pressable
                          onPress={() => {
                            device.selection()
                            setChartMetric('wins')
                          }}
                          className={cn(
                            'btn-press rounded-lg px-2.5 py-1 border',
                            chartMetric === 'wins'
                              ? 'bg-success-soft border-success'
                              : 'bg-surface border-border'
                          )}
                        >
                          <Text
                            numberOfLines={1}
                            className={cn(
                              'text-xs font-bold',
                              chartMetric === 'wins' ? 'text-success' : 'text-muted'
                            )}
                          >
                            Wins
                          </Text>
                        </Pressable>
                      </View>
                    </View>

                    <BarChartView
                      dataJson={chartJson}
                      selectedIndex={selectedBarIndex}
                      gridColor="#443d65"
                      ruleColor="#ffdc37"
                      onSelectIndex={setSelectedBarIndex}
                      layout={{ height: 120 }}
                    />

                    <View className="flex flex-row justify-between px-1">
                      {detail.progressBuckets.map((b, idx) => (
                        <Text
                          key={b.label}
                          numberOfLines={1}
                          className={cn(
                            'text-xs font-mono',
                            selectedBarIndex === idx ? 'text-gold font-bold' : 'text-muted'
                          )}
                        >
                          {b.label}
                        </Text>
                      ))}
                    </View>
                  </View>

                  {/* Core Stat Grid */}
                  <View className="flex flex-col gap-2">
                    <View className="flex flex-row gap-2">
                      <StatTile
                        label="3-Dart Avg"
                        value={detail.entry.threeDartAvg.toFixed(1)}
                        sub={
                          detail.entry.avgDeltaWeek !== null
                            ? `${detail.entry.avgDeltaWeek >= 0 ? '+' : ''}${detail.entry.avgDeltaWeek} vs last wk`
                            : undefined
                        }
                        tone="gold"
                      />
                      <StatTile
                        label="Win Rate"
                        value={`${detail.entry.winRate}%`}
                        sub={`${detail.entry.wins}W – ${detail.entry.matchesPlayed - detail.entry.wins}L`}
                        tone="emerald"
                      />
                    </View>

                    <View className="flex flex-row gap-2">
                      <StatTile
                        label="Best Visit"
                        value={String(detail.entry.bestVisit)}
                        sub={`180s:${detail.entry.oneEighties} · 140+:${detail.entry.ton40s} · 100+:${detail.entry.tons}`}
                        tone="cyan"
                      />
                      <StatTile
                        label="Checkout"
                        value={
                          detail.entry.checkoutRate !== null ? `${detail.entry.checkoutRate}%` : '—'
                        }
                        sub={
                          detail.entry.highestCheckout > 0
                            ? `High out ${detail.entry.highestCheckout}`
                            : 'No X01 outs yet'
                        }
                      />
                    </View>

                    <View className="flex flex-row gap-2">
                      <StatTile
                        label="First-9 Avg"
                        value={
                          detail.entry.firstNineAvg !== null ? detail.entry.firstNineAvg.toFixed(1) : '—'
                        }
                        sub={
                          detail.entry.cricketMpr !== null
                            ? `Cricket MPR ${detail.entry.cricketMpr.toFixed(2)}`
                            : `${detail.entry.dartsThrown} darts`
                        }
                      />
                      <StatTile
                        label="Favorite Bed"
                        value={detail.entry.favoriteBed ?? '—'}
                        sub={
                          detail.entry.favoriteBedHits > 0
                            ? `${detail.entry.favoriteBedHits} hits · Streak ${detail.entry.bestStreak}`
                            : `Best streak ${detail.entry.bestStreak}`
                        }
                      />
                    </View>
                  </View>

                  {/* Head-to-Head Rivalries */}
                  {detail.headToHead.length > 0 ? (
                    <View className="flex flex-col rounded-2xl bg-background p-3.5 gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                        Head-to-Head Rivalries
                      </Text>
                      {detail.headToHead.map((h) => {
                        const opp = playerMap.get(h.opponentId)
                        if (!opp) return null
                        const winning = h.wins > h.losses
                        const losing = h.losses > h.wins
                        return (
                          <View
                            key={h.opponentId}
                            className="flex flex-row items-center justify-between py-1"
                          >
                            <PlayerBadge player={opp} size="sm" />
                            <Text
                              numberOfLines={1}
                              className={cn(
                                'text-sm font-bold font-mono',
                                winning ? 'text-success' : losing ? 'text-danger' : 'text-muted'
                              )}
                            >
                              {h.wins} – {h.losses}
                            </Text>
                          </View>
                        )
                      })}
                    </View>
                  ) : null}

                  {/* Mode Breakdown */}
                  {detail.modeBreakdown.length > 0 ? (
                    <View className="flex flex-col rounded-2xl bg-background p-3.5 gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                        By Game Mode
                      </Text>
                      <View className="flex flex-row flex-wrap gap-2">
                        {detail.modeBreakdown.map((m) => (
                          <View
                            key={m.mode}
                            className="flex flex-col rounded-xl bg-surface border border-border px-3 py-2 gap-0.5"
                          >
                            <Text numberOfLines={1} className="text-foreground text-xs font-bold">
                              {MODE_LABELS[m.mode]}
                            </Text>
                            <Text numberOfLines={1} className="text-muted text-xs font-mono">
                              {m.wins}W / {m.played}G ({m.winRate}%)
                            </Text>
                          </View>
                        ))}
                      </View>
                    </View>
                  ) : null}

                  {/* Recent Matches */}
                  {detail.recentMatches.length > 0 ? (
                    <View className="flex flex-col rounded-2xl bg-background p-3.5 gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                        Recent Matches
                      </Text>
                      {detail.recentMatches.slice(0, 6).map((m) => {
                        const won = m.winnerId === selectedPlayer.id
                        const me = m.players.find((p) => p.playerId === selectedPlayer.id)
                        return (
                          <View
                            key={m.id}
                            className="flex flex-row items-center justify-between rounded-xl bg-surface border border-border px-3 py-2"
                          >
                            <View className="flex flex-col gap-0.5 flex-1">
                              <Text numberOfLines={1} className="text-foreground text-xs font-bold">
                                {m.modeSummary}
                              </Text>
                              <Text numberOfLines={1} className="text-muted text-xs font-mono">
                                {formatShortDate(m.completedAt)} · 3DA{' '}
                                {me ? me.threeDartAvg.toFixed(1) : '—'}
                              </Text>
                            </View>
                            <View
                              className={cn(
                                'rounded-lg px-2.5 py-1 border',
                                won
                                  ? 'bg-success-soft border-success'
                                  : 'bg-surface-secondary border-border'
                              )}
                            >
                              <Text
                                numberOfLines={1}
                                className={cn(
                                  'text-xs font-bold font-mono',
                                  won ? 'text-success' : 'text-muted'
                                )}
                              >
                                {won ? 'WIN' : `#${m.standings.indexOf(selectedPlayer.id) + 1}`}
                              </Text>
                            </View>
                          </View>
                        )
                      })}
                    </View>
                  ) : null}
                </View>
              ) : null}
            </ScrollView>
          </View>
        </View>
      )}
    </View>
  )
}
