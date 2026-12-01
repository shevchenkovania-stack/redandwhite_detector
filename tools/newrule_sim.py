#!/usr/bin/env python3
"""Повтор правила счёта по настоящему features.csv — до сборки APK.

Нужен для одного вопроса: сколько событий даст ПРАВИЛО на уже снятом прогоне.
Dart-код здесь не вызывается, поэтому в файле живёт КАРТОЧКА ПРАВИЛА — те же
числа, что читает `LampConfig`, и тот же порядок шага (значение входит в окно,
решение считается по окну вместе с ним). Расхождение с детектором видно по
`lit_white`/`lit_red` тех же CSV: они печатаются рядом.

Ряд-носитель каждой лампы берётся из шагов калибровки — как `HsvSignature
.probe`: тот из четырёх рядов, который поднялся над фоном сильнее всех
(журнал 78). Без калибровочных окон в CSV правило не проверяется.

Запуск:  python tools/newrule_sim.py <features.csv> [порог_подъёма] [-v]
"""
import csv
import sys

ROWS = ('white_cool_frac', 'white_warm_frac', 'red_cool_frac', 'red_warm_frac')
STEPS = ('bg', 'white_on', 'red_on', 'both_on')
# Те же числа, что в LampConfig: окно пола, его процентиль, множитель шума,
# абсолютный минимум и потолок порога, гистерезис гашения, подтверждения.
WIN, PCT, SIGMAS = 20, 0.2, 6.0
MIN_RISE, MAX_LEVEL = 0.06, 0.40
OFF_RATIO, ON_CONFIRM, OFF_CONFIRM = 0.6, 2, 3


def f(row, key):
    try:
        return float(row.get(key) or 0.0)
    except ValueError:
        return 0.0


def quantile(vals, q):
    """Квантиль с линейной интерполяцией — как numpy.percentile, как в Dart."""
    if not vals:
        return None
    pos = (len(vals) - 1) * q
    lo = int(pos // 1)
    hi = min(lo + 1, len(vals) - 1)
    return vals[lo] + (vals[hi] - vals[lo]) * (pos - lo)


class Win:
    """Скользящее окно одного ряда: пол, устойчивый шум (MAD), размах."""

    def __init__(self):
        self.v = []

    def add(self, x):
        self.v.append(x)
        del self.v[:-WIN]

    @property
    def s(self):
        return sorted(self.v)

    @property
    def ready(self):
        return len(self.v) >= max(5, -(-WIN // 2))

    @property
    def floor(self):
        return quantile(self.s, PCT)

    @property
    def sigma(self):
        if len(self.v) < 3:
            return 0.0
        med = quantile(self.s, 0.5)
        return 1.4826 * (quantile(sorted(abs(x - med) for x in self.v), 0.5) or 0.0)

    @property
    def span(self):
        s = self.s
        return (quantile(s, 0.95) - quantile(s, 0.05)) if len(s) >= 5 else None

    def level(self):
        cap = MAX_LEVEL
        sp = self.span
        if sp and sp > 0:
            cap = min(cap, max(MIN_RISE, 0.5 * sp))
        return max(MIN_RISE, min(SIGMAS * self.sigma, cap))

    def rise(self, x):
        fl = self.floor
        return max(0.0, x - fl) if fl is not None else None


def carriers(rows):
    """Индексы рядов-носителей (белая, красная) по шагам калибровки."""
    acc = {}
    for r in rows:
        st = (r.get('calibration_step') or '').strip()
        if st in STEPS:
            acc.setdefault(st, []).append([f(r, c) for c in ROWS])
    if not all(s in acc for s in ('bg', 'white_on', 'red_on')):
        return None
    bg = [sum(col) / len(col) for col in zip(*acc['bg'])]
    out = []
    for st in ('white_on', 'red_on'):
        mean = [sum(col) / len(col) for col in zip(*acc[st])]
        out.append(max(range(4), key=lambda i: mean[i] - bg[i]))
    return out[0], out[1]


def replay(rows, w_row, r_row):
    """Один проход по кадрам. Возвращает номера кадров, где открылось событие."""
    wins = [Win() for _ in range(4)]
    lit = [False, False]
    on = [0, 0]
    off = [0, 0]
    events = [[], []]
    for n, r in enumerate(rows):
        vals = [f(r, c) for c in ROWS]
        # Окно носителя горящей лампы стоит: горение дольше ~0,7 с иначе
        # съедается полом, и лампа «гаснет» на ходу (журнал 78).
        for i, w in enumerate(wins):
            if (i == w_row and lit[0]) or (i == r_row and lit[1]):
                continue
            w.add(vals[i])
        if not (wins[w_row].ready and wins[r_row].ready):
            continue
        rise = [w.rise(v) for w, v in zip(wins, vals)]
        hot = [rise[w_row] > wins[w_row].level(), rise[r_row] > wins[r_row].level()]
        if hot[0] and hot[1]:
            # Обе лампы разом не вспыхивают (§6.10): виновник — кто сильнее
            # относительно СВОЕГО порога. В Dart спор решает выученная граница.
            lead = (rise[w_row] - wins[w_row].level()) >= (
                rise[r_row] - wins[r_row].level()
            )
            hot = [lead, not lead]
        cold = [
            vals[w_row] <= wins[w_row].floor + OFF_RATIO * wins[w_row].level(),
            vals[r_row] <= wins[r_row].floor + OFF_RATIO * wins[r_row].level(),
        ]
        for i, is_hot in enumerate(hot):
            on[i] = on[i] + 1 if is_hot else 0
            off[i] = off[i] + 1 if cold[i] else 0
            if not lit[i] and on[i] >= ON_CONFIRM:
                lit[i] = True
                events[i].append(n)
            elif lit[i] and off[i] >= OFF_CONFIRM:
                lit[i] = False
    return events


def counted(rows, key):
    """Сколько событий записал детектор в этом же CSV."""
    return sum(
        1 for a, b in zip(rows, rows[1:])
        if b.get(key) == '1' and a.get(key) != '1'
    )


def main():
    sys.stdout.reconfigure(encoding='utf-8')
    argv = [a for a in sys.argv[1:] if a != '-v']
    verbose = '-v' in sys.argv
    if not argv:
        print(__doc__)
        return 2
    global MIN_RISE
    if len(argv) > 1:
        MIN_RISE = float(argv[1])
    with open(argv[0], encoding='utf-8', newline='') as fh:
        rows = list(csv.DictReader(fh))
    pair = carriers(rows)
    if pair is None:
        print('в CSV нет шагов калибровки — носителей взять нечем')
        return 1
    w_row, r_row = pair
    print(f'носители: белая = {ROWS[w_row]}, красная = {ROWS[r_row]} '
          f'(порог подъёма {MIN_RISE})')
    run = [r for r in rows if not (r.get('calibration_step') or '').strip()]
    for label, part in (('весь прогон', rows), ('только бой', run)):
        if not part:
            continue
        ev = replay(part, w_row, r_row)
        print(f'{label}: в CSV было Б={counted(part, "lit_white")} '
              f'К={counted(part, "lit_red")} -> по правилу '
              f'Б={len(ev[0])} К={len(ev[1])}')
        if verbose:
            print('   белая открылась на кадрах:', ev[0] or 'нет')
            print('   красная открылась на кадрах:', ev[1] or 'нет')
    return 0


if __name__ == '__main__':
    sys.exit(main())
