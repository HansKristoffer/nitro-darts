import { useState } from 'react'
import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { Text, View } from '@nucss/nitro-ui'
import { ActionButton } from '~/components/ActionButton'
import type { ScoreMultiplier, VisitDart } from '~/darts/visit'

const SEGMENTS = [
  1, 2, 3, 4, 5,
  6, 7, 8, 9, 10,
  11, 12, 13, 14, 15,
  16, 17, 18, 19, 20,
] as const

export interface DartScoreEditorProps {
  dart: VisitDart
  onApply: (segment: number, multiplier: ScoreMultiplier) => void
  onClose: () => void
}

export function DartScoreEditor({ dart, onApply, onClose }: DartScoreEditorProps) {
  const [multiplier, setMultiplier] = useState<ScoreMultiplier>(
    dart.multiplier === 0 ? 1 : dart.multiplier
  )

  return (
    <View className="rounded-xl bg-surface border border-warning p-3 gap-2.5">
      <View className="flex-row items-center justify-between">
        <Text className="text-warning text-xs font-semibold">
          Fix Dart {dart.slot} (detected: {dart.detected.label})
        </Text>
        <Pressable onPress={onClose} className="btn-press px-2 py-0.5">
          <Text className="text-muted text-xs font-semibold">Close</Text>
        </Pressable>
      </View>

      {/* Multiplier & special beds */}
      <View className="flex-row gap-1.5">
        {([
          { label: 'S', value: 1 as const },
          { label: 'D', value: 2 as const },
          { label: 'T', value: 3 as const },
        ]).map((opt) => (
          <Pressable
            key={opt.label}
            onPress={() => setMultiplier(opt.value)}
            className={cn(
              'btn-press flex-1 rounded-lg border py-1.5 items-center',
              multiplier === opt.value
                ? 'bg-accent border-accent'
                : 'bg-surface-secondary border-border'
            )}
          >
            <Text
              className={cn(
                'text-xs font-bold font-mono',
                multiplier === opt.value ? 'text-background' : 'text-foreground'
              )}
            >
              {opt.label}
            </Text>
          </Pressable>
        ))}

        <Pressable
          onPress={() => onApply(25, 1)}
          className="btn-press rounded-lg border border-border bg-surface-secondary px-2.5 py-1.5 items-center"
        >
          <Text className="text-foreground text-xs font-semibold font-mono">25</Text>
        </Pressable>
        <Pressable
          onPress={() => onApply(25, 2)}
          className="btn-press rounded-lg border border-border bg-surface-secondary px-2.5 py-1.5 items-center"
        >
          <Text className="text-foreground text-xs font-semibold font-mono">50</Text>
        </Pressable>
        <Pressable
          onPress={() => onApply(0, 0)}
          className="btn-press rounded-lg border border-danger bg-danger-soft px-2.5 py-1.5 items-center"
        >
          <Text className="text-danger text-xs font-semibold font-mono">MISS</Text>
        </Pressable>
      </View>

      {/* 1..20 grid */}
      <View className="gap-1.5">
        {[0, 5, 10, 15].map((rowOffset) => (
          <View key={rowOffset} className="flex-row gap-1.5">
            {SEGMENTS.slice(rowOffset, rowOffset + 5).map((seg) => {
              const selected = dart.segment === seg && dart.multiplier === multiplier
              return (
                <Pressable
                  key={seg}
                  onPress={() => onApply(seg, multiplier)}
                  className={cn(
                    'btn-press flex-1 rounded-lg border py-2 items-center',
                    selected
                      ? 'bg-accent-soft border-accent'
                      : 'bg-background border-border'
                  )}
                >
                  <Text
                    className={cn(
                      'text-xs font-bold font-mono',
                      selected ? 'text-accent' : 'text-foreground'
                    )}
                  >
                    {seg}
                  </Text>
                </Pressable>
              )
            })}
          </View>
        ))}
      </View>

      {dart.corrected ? (
        <ActionButton
          label={`Reset to detected (${dart.detected.label})`}
          onPress={() =>
            onApply(
              Math.round(dart.detected.segment),
              Math.max(0, Math.min(3, Math.round(dart.detected.multiplier))) as ScoreMultiplier
            )
          }
        />
      ) : null}
    </View>
  )
}
