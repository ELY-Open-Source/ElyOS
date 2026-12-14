pragma ComponentBehavior: Bound

// The weather item's popout (docs/design.md section 7, weather): the current temperature, condition and place over five days of forecast; the unset, loading or error state alone before a forecast; a failed update under the older forecast with its time.
import QtQuick
import Ely.Generated
import qs
import qs.modules.weather
import qs.components

PopoutContent {
    id: content

    required property real room
    readonly property var forecast: Weather.forecast
    readonly property bool hasForecast: forecast !== null
    readonly property var dayLabels: hasForecast ? forecast.days.map((day, i) => i === 0 ? Strings.text("weather.today") : Strings.formatDate(day.date, "weather.format.day")) : []
    readonly property var rangeLabels: hasForecast ? forecast.days.map(day => Strings.text("weather.range").replace("{low}", () => day.low).replace("{high}", () => day.high)) : []
    // The forecast's columns line up: each as wide as its widest label.
    readonly property real dayWidth: Math.max(0, ...dayLabels.map(label => Math.ceil(metrics.advanceWidth(label))))
    readonly property real rangeWidth: Math.max(0, ...rangeLabels.map(label => Math.ceil(metrics.advanceWidth(label))))

    FontMetrics {
        id: metrics

        font.family: Theme.font.family.sans
        font.pixelSize: Theme.font.size.md
    }

    PopoutLine {
        visible: !content.hasForecast
        room: content.room
        text: Strings.text(Weather.status === "unset" ? "weather.unset" : Weather.status === "error" ? "weather.error" : "weather.loading")
        color: Weather.status === "error" ? Theme.color.danger : Theme.color.fgMuted
    }

    Row {
        visible: content.hasForecast
        spacing: Theme.space.md

        Icon {
            anchors.verticalCenter: parent.verticalCenter
            glyph: content.forecast?.condition.icon ?? ""
            size: Theme.size.icon.xl
        }

        Column {
            anchors.verticalCenter: parent.verticalCenter

            PopoutLine {
                room: content.room - Theme.size.icon.xl - Theme.space.md
                text: content.hasForecast ? Strings.text("weather.temperature").replace("{value}", () => content.forecast.temperature) : ""
                font.pixelSize: Theme.font.size.xxl
                font.weight: Theme.font.weight.medium
            }

            PopoutLine {
                room: content.room - Theme.size.icon.xl - Theme.space.md
                text: content.hasForecast ? Strings.text(content.forecast.condition.key) : ""
                color: Theme.color.fgMuted
            }

            PopoutLine {
                room: content.room - Theme.size.icon.xl - Theme.space.md
                text: Weather.location?.name ?? ""
                color: Theme.color.fgSubtle
                font.pixelSize: Theme.font.size.sm
            }
        }
    }

    Row {
        visible: content.hasForecast && Weather.failed
        spacing: Theme.space.sm

        PopoutLine {
            room: content.room / 2
            text: Strings.text("weather.error")
            color: Theme.color.danger
            font.pixelSize: Theme.font.size.sm
        }

        PopoutLine {
            room: content.room / 2 - Theme.space.sm
            text: content.hasForecast ? Strings.text("weather.updated").replace("{time}", () => Strings.formatDate(Weather.updated, "common.format.time")) : ""
            color: Theme.color.fgSubtle
            font.pixelSize: Theme.font.size.sm
        }
    }

    Repeater {
        model: content.hasForecast ? content.forecast.days : []

        Row {
            id: dayRow

            required property var modelData
            required property int index

            spacing: Theme.space.lg

            PopoutLine {
                anchors.verticalCenter: parent.verticalCenter
                room: content.dayWidth
                width: content.dayWidth
                text: content.dayLabels[dayRow.index] ?? ""
            }

            Icon {
                anchors.verticalCenter: parent.verticalCenter
                glyph: dayRow.modelData.condition.icon
                size: Theme.size.icon.md
                color: Theme.color.fgMuted
            }

            PopoutLine {
                anchors.verticalCenter: parent.verticalCenter
                room: content.rangeWidth
                width: content.rangeWidth
                horizontalAlignment: Text.AlignRight
                text: content.rangeLabels[dayRow.index] ?? ""
                color: Theme.color.fgMuted
            }
        }
    }
}
