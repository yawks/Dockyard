import SwiftUI

/// A month grid: today in red, the selected day ringed, and a dot under days that have
/// something on them. Arrows change the month; the middle dot jumps back to today.
struct MonthView: View {
    @Binding var month: Date
    @Binding var selected: Date
    /// Start of day → dot colour.
    var marks: [Date: Color] = [:]

    var body: some View {
        let cal = Calendar.current
        let days = cal.range(of: .day, in: .month, for: month)!.count
        let leading = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let symbols = Array(cal.veryShortWeekdaySymbols[(cal.firstWeekday - 1)...] + cal.veryShortWeekdaySymbols[..<(cal.firstWeekday - 1)])
        let cells: [Int?] = Array(repeating: nil, count: leading) + (1...days).map { Optional($0) }

        VStack(spacing: 6) {
            HStack {
                Text(month, format: .dateTime.month(.wide).year()).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                Button {
                    month = cal.dateInterval(of: .month, for: Date())!.start
                    selected = cal.startOfDay(for: Date())
                } label: { Image(systemName: "circle.fill").font(.system(size: 6)) }
                Button { shift(1) } label: { Image(systemName: "chevron.right") }
            }
            .buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(symbols.indices, id: \.self) { Text(symbols[$0]).font(.caption2).foregroundStyle(.secondary) }
                ForEach(cells.indices, id: \.self) { i in
                    if let d = cells[i] {
                        let date = cal.date(byAdding: .day, value: d - 1, to: month)!
                        day(d, date)
                    } else {
                        Color.clear.frame(width: 26, height: 28)
                    }
                }
            }
        }
    }

    private func day(_ d: Int, _ date: Date) -> some View {
        let cal = Calendar.current
        let today = cal.isDateInToday(date)
        let isSelected = cal.isDate(date, inSameDayAs: selected)
        return Button { selected = date } label: {
            VStack(spacing: 1) {
                Text("\(d)")
                    .font(.system(size: 12, weight: today ? .semibold : .regular)).monospacedDigit()
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(today ? Color.red : .clear))
                    .overlay(Circle().strokeBorder(Color.ink.opacity(isSelected && !today ? 0.6 : 0), lineWidth: 1))
                    .foregroundStyle(today ? .white : .primary)
                Circle().fill(marks[date] ?? .clear).frame(width: 4, height: 4)
            }
            .frame(width: 26, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func shift(_ n: Int) {
        month = Calendar.current.date(byAdding: .month, value: n, to: month)!
    }
}
