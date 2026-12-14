import SwiftUI

struct ShortcutsHelpView: View {
    @Environment(\.dismiss) private var dismiss
    private let sections: [(String, [(String, String)])] = [
        ("Добавление", [
            ("⌘N", "Новая загрузка"),
            ("⌘V", "Вставить ссылку из буфера и сразу скачать"),
            ("⌘⌥V", "Команда вставки из меню"),
            ("⌘⇧N", "Пакетное добавление ссылок"),
            ("⌘T", "Добавить torrent-файл"),
            ("⌘⇧W", "Скачать сайт")
        ]),
        ("Управление", [
            ("⌘R", "Старт/возобновить выбранные"),
            ("⌘P", "Пауза выбранных"),
            ("⌘⇧R", "Повторить выбранные"),
            ("⌘⌥X", "Отменить выбранные"),
            ("⌘⌫", "Удалить выбранные"),
            ("⌘⌥P", "Пауза для всех"),
            ("⌘⌥R", "Возобновить все")
        ]),
        ("Навигация и файлы", [
            ("↑ / ↓", "Переход по списку"),
            ("⇧↑ / ⇧↓", "Расширить выбор"),
            ("⌘A", "Выбрать все видимые"),
            ("Esc", "Снять выбор"),
            ("Space", "Превью выбранного файла"),
            ("Enter", "Открыть выбранный файл"),
            ("⌘O", "Открыть файл"),
            ("⌘⇧F", "Показать в Finder"),
            ("⌘⇧C", "Копировать URL"),
            ("⌘L", "Обновить ссылку выбранной загрузки"),
            ("⌘I", "Показать/скрыть детали"),
            ("⌘F", "Перейти в поиск")
        ]),
        ("Справка", [
            ("⌘/", "Открыть эту таблицу"),
            ("⌘,", "Настройки")
        ])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Сочетания клавиш", systemImage: "keyboard")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text("⌘V работает вне текстовых полей и запускает скачивание сразу")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Закрыть")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(sections, id: \.0) { section in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(section.0)
                                .font(.headline)
                            ForEach(section.1, id: \.0) { shortcut in
                                HStack(spacing: 14) {
                                    Text(shortcut.0)
                                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                                        .frame(width: 72, alignment: .leading)
                                        .padding(.vertical, 3)
                                        .padding(.horizontal, 6)
                                        .background(.quaternary.opacity(0.5))
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    Text(shortcut.1)
                                        .font(.callout)
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(22)
        .frame(minWidth: 620, minHeight: 520)
        .onExitCommand {
            dismiss()
        }
    }
}
