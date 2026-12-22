/****************************************************************************
 *
 * (c) 2009-2020 QGROUNDCONTROL PROJECT <http://www.qgroundcontrol.org>
 *
 * QGroundControl is licensed according to the terms in the file
 * COPYING.md in the root of the source code directory.
 *
 ****************************************************************************/

import QtQuick 2.12

import QGroundControl               1.0
import QGroundControl.Controls      1.0
import QGroundControl.Controllers   1.0
import QGroundControl.ScreenTools   1.0
import QGroundControl.DhakshaCamera 1.0

Item {
    id:         _root
    visible:    QGroundControl.videoManager.hasVideo
    clip:       true    // DhakshaGroundControl: zoom beyond the camera's own magnifies the video inside this area

    property Item pipState: videoPipState
    QGCPipState {
        id:         videoPipState
        pipOverlay: _pipOverlay
        isDark:     true

        onWindowAboutToOpen: {
            QGroundControl.videoManager.stopVideo()
            videoStartDelay.start()
        }

        onWindowAboutToClose: {
            QGroundControl.videoManager.stopVideo()
            videoStartDelay.start()
        }

        onStateChanged: {
            if (pipState.state !== pipState.fullState) {
                QGroundControl.videoManager.fullScreen = false
            }
        }
    }

    Timer {
        id:           videoStartDelay
        interval:     2000;
        running:      false
        repeat:       false
        onTriggered:  QGroundControl.videoManager.startVideo()
    }

    //-- Video Streaming
    FlightDisplayViewVideo {
        id:             videoStreaming
        anchors.fill:   parent
        useSmallFont:   _root.pipState.state !== _root.pipState.fullState
        visible:        QGroundControl.videoManager.isGStreamer
        scale:          DhakshaCameraManager.camera ? DhakshaCameraManager.camera.screenZoom : 1
    }
    //-- UVC Video (USB Camera or Video Device)
    Loader {
        id:             cameraLoader
        anchors.fill:   parent
        visible:        !QGroundControl.videoManager.isGStreamer
        source:         QGroundControl.videoManager.uvcEnabled ? "qrc:/qml/FlightDisplayViewUVC.qml" : "qrc:/qml/FlightDisplayViewDummy.qml"
    }

    QGCLabel {
        text: qsTr("Double-click to exit full screen")
        font.pointSize: ScreenTools.largeFontPointSize
        visible: QGroundControl.videoManager.fullScreen && flyViewVideoMouseArea.containsMouse
        anchors.centerIn: parent
    }

    // DhakshaGroundControl AI follow: the operator drags a box round a target on the video and the gimbal
    // keeps it in the middle. Offered when it is switched on under the camera settings.
    property bool _aiFollowOffered: DhakshaCameraManager.aiFollowEnabled && DhakshaCameraManager.camera
                                    && DhakshaCameraManager.camera.controlSupported
                                    && pipState.state === pipState.fullState && videoStreaming.visible

    on_AiFollowOfferedChanged: if (!_aiFollowOffered) targetTracker.stop()

    DhakshaTargetTracker {
        id:         targetTracker
        source:     videoStreaming
        // Recognised objects of the ticked categories are boxed while no target is followed
        detecting:  _aiFollowOffered && DhakshaCameraManager.detectionEnabledCount > 0
        onMessage:  followMessage.show(text)
    }

    MouseArea {
        id: flyViewVideoMouseArea
        anchors.fill:       parent
        enabled:            pipState.state === pipState.fullState
        hoverEnabled: true
        preventStealing:    _aiFollowOffered || _gestureOffered
        onDoubleClicked:    QGroundControl.videoManager.fullScreen = !QGroundControl.videoManager.fullScreen

        property bool   _boxing:    false
        property point  _from:      Qt.point(0, 0)
        property point  _to:        Qt.point(0, 0)

        // Gimbal gesture: with the on-screen gimbal joystick hidden, dragging on the video turns the gimbal.
        // The press point is the centre of an invisible joystick: the further the finger moves from it, the
        // faster the gimbal turns, and lifting the finger stops it. With AI follow on, a drag draws the box.
        readonly property var  _camera:         DhakshaCameraManager.camera
        readonly property bool _gestureOffered: _camera && _camera.controlSupported && !DhakshaCameraManager.gimbalControlsShown
                                                && !_aiFollowOffered && pipState.state === pipState.fullState
        readonly property real _fullDrag:       Math.max(ScreenTools.defaultFontPixelHeight * 6, height * 0.3)
        readonly property real _dragThreshold:  ScreenTools.defaultFontPixelHeight * 0.5
        property real _pressX:      0
        property real _pressY:      0
        property bool _dragging:    false
        property bool _turning:     false
        property int  _yawSent:     0
        property int  _pitchSent:   0

        function _gestureSpeed(distance) {
            var fraction = Math.max(-1, Math.min(1, distance / _fullDrag))
            return Math.round((fraction < 0 ? -1 : 1) * fraction * fraction * 100)
        }

        function _gestureTurn(x, y) {
            var limit = DhakshaCameraManager.gimbalMaxSpeed / 60
            var yaw   = Math.round(_gestureSpeed(x - _pressX) * limit)
            var pitch = Math.round(_gestureSpeed(_pressY - y) * limit)
            _turning = true
            gestureMark.fingerX = x
            gestureMark.fingerY = y
            if (yaw !== _yawSent || pitch !== _pitchSent) {
                _yawSent   = yaw
                _pitchSent = pitch
                _camera.gimbalSpeed(yaw, pitch)
            }
        }

        function _gestureStop() {
            _dragging = false
            if (_turning) {
                _turning   = false
                _yawSent   = 0
                _pitchSent = 0
                if (_camera) {
                    _camera.gimbalStop()
                }
            }
        }

        on_GestureOfferedChanged: if (!_gestureOffered) _gestureStop()

        onPressed: {
            _pressX   = mouse.x
            _pressY   = mouse.y
            _dragging = false
            if (_aiFollowOffered) {
                _boxing = true
                _from   = mapToItem(videoStreaming, mouse.x, mouse.y)
                _to     = _from
            }
        }
        onPositionChanged: {
            if (_boxing) {
                _to = mapToItem(videoStreaming, mouse.x, mouse.y)
            } else if (_gestureOffered && pressed) {
                if (!_dragging && (Math.abs(mouse.x - _pressX) >= _dragThreshold || Math.abs(mouse.y - _pressY) >= _dragThreshold)) {
                    _dragging = true
                }
                if (_dragging) {
                    _gestureTurn(mouse.x, mouse.y)
                }
            }
        }
        onCanceled: { _boxing = false; _gestureStop() }
        onReleased: {
            _gestureStop()
            if (!_boxing) {
                return
            }
            _boxing = false
            var x = Math.min(_from.x, _to.x)
            var y = Math.min(_from.y, _to.y)
            var w = Math.abs(_to.x - _from.x)
            var h = Math.abs(_to.y - _from.y)
            // A tap or a tiny drag is not a box; a tap on a recognised object follows that object
            if (w < ScreenTools.defaultFontPixelHeight * 1.5 || h < ScreenTools.defaultFontPixelHeight * 1.5) {
                var tapX = _to.x / videoStreaming.width
                var tapY = _to.y / videoStreaming.height
                var found = targetTracker.detections
                for (var i = 0; i < found.length; i++) {
                    var object = found[i]
                    if (tapX >= object.x && tapX <= object.x + object.width && tapY >= object.y && tapY <= object.y + object.height) {
                        followMessage.show(qsTr("Following %1").arg(object.label))
                        targetTracker.start(object.x, object.y, object.width, object.height)
                        break
                    }
                }
                return
            }
            targetTracker.start(x / videoStreaming.width, y / videoStreaming.height,
                                w / videoStreaming.width, h / videoStreaming.height)
        }
    }

    // Where the gimbal drag started and where the finger is now
    Item {
        id:             gestureMark
        anchors.fill:   parent
        visible:        flyViewVideoMouseArea._turning

        property real fingerX: 0
        property real fingerY: 0
        readonly property real _ring: ScreenTools.defaultFontPixelHeight * 2
        readonly property real _dot:  ScreenTools.defaultFontPixelHeight * 0.9

        Rectangle {
            x:              flyViewVideoMouseArea._pressX - width / 2
            y:              flyViewVideoMouseArea._pressY - height / 2
            width:          gestureMark._ring
            height:         width
            radius:         width / 2
            color:          "transparent"
            border.color:   "white"
            border.width:   2
            opacity:        0.7
        }
        Rectangle {
            x:          gestureMark.fingerX - width / 2
            y:          gestureMark.fingerY - height / 2
            width:      gestureMark._dot
            height:     width
            radius:     width / 2
            color:      "#F26522"
        }
    }

    // Green crosshair at the exact centre of the video picture; switched on and off under the camera settings.
    // Centred on the video item itself, so it stays in the middle at any zoom and any window size
    Item {
        id:                 crosshair
        anchors.centerIn:   videoStreaming
        width:              ScreenTools.defaultFontPixelHeight * 5
        height:             width
        visible:            DhakshaCameraManager.crosshairShown && DhakshaCameraManager.camera
                            && pipState.state === pipState.fullState && videoStreaming.visible

        readonly property real  _gap:   width * 0.14
        readonly property real  _line:  2
        readonly property color _green: "#00FF00"

        Rectangle {
            anchors.centerIn:   parent
            width:              parent.width * 0.5
            height:             width
            radius:             width / 2
            color:              "transparent"
            border.color:       crosshair._green
            border.width:       crosshair._line
        }
        Rectangle { color: crosshair._green; height: crosshair._line; width: parent.width / 2 - crosshair._gap; anchors.left: parent.left; anchors.verticalCenter: parent.verticalCenter }
        Rectangle { color: crosshair._green; height: crosshair._line; width: parent.width / 2 - crosshair._gap; anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter }
        Rectangle { color: crosshair._green; width: crosshair._line; height: parent.height / 2 - crosshair._gap; anchors.top: parent.top; anchors.horizontalCenter: parent.horizontalCenter }
        Rectangle { color: crosshair._green; width: crosshair._line; height: parent.height / 2 - crosshair._gap; anchors.bottom: parent.bottom; anchors.horizontalCenter: parent.horizontalCenter }
        Rectangle { color: crosshair._green; width: crosshair._line * 2; height: width; radius: width / 2; anchors.centerIn: parent }
    }

    // Drawn beside the video item, never inside it: the tracker looks at the video item's picture
    Item {
        id:             followOverlay
        anchors.fill:   parent
        scale:          videoStreaming.scale
        visible:        _aiFollowOffered

        Rectangle {
            visible:        flyViewVideoMouseArea._boxing
            x:              Math.min(flyViewVideoMouseArea._from.x, flyViewVideoMouseArea._to.x)
            y:              Math.min(flyViewVideoMouseArea._from.y, flyViewVideoMouseArea._to.y)
            width:          Math.abs(flyViewVideoMouseArea._to.x - flyViewVideoMouseArea._from.x)
            height:         Math.abs(flyViewVideoMouseArea._to.y - flyViewVideoMouseArea._from.y)
            color:          "transparent"
            border.color:   "white"
            border.width:   2
        }

        // Recognised objects: touch one to follow it
        Repeater {
            model: targetTracker.active ? [] : targetTracker.detections
            Rectangle {
                x:              modelData.x * followOverlay.width
                y:              modelData.y * followOverlay.height
                width:          modelData.width * followOverlay.width
                height:         modelData.height * followOverlay.height
                color:          "transparent"
                border.color:   "#FFD600"
                border.width:   2

                QGCLabel {
                    anchors.bottom:     parent.top
                    anchors.left:       parent.left
                    text:               modelData.label + " " + modelData.score + "%"
                    color:              "#FFD600"
                    font.pointSize:     ScreenTools.smallFontPointSize
                    style:              Text.Outline
                    styleColor:         "black"
                }
            }
        }

        Rectangle {
            visible:        targetTracker.active
            x:              targetTracker.target.x * parent.width
            y:              targetTracker.target.y * parent.height
            width:          targetTracker.target.width * parent.width
            height:         targetTracker.target.height * parent.height
            color:          "transparent"
            border.color:   targetTracker.lost ? "#E53935" : "#43A047"
            border.width:   3

            // Close (X) at the top right corner of the box: ends the follow and removes the box. Kept the
            // same size on screen whatever the video magnification
            Rectangle {
                id:                 followClose
                anchors.top:        parent.top
                anchors.right:      parent.right
                width:              ScreenTools.defaultFontPixelHeight * 1.5
                height:             width
                radius:             width / 2
                scale:              1 / followOverlay.scale
                transformOrigin:    Item.TopRight
                color:              followCloseArea.pressed ? "#E53935" : "#C0202020"
                border.color:       "white"
                border.width:       1

                QGCLabel {
                    anchors.centerIn:   parent
                    text:               "\u00D7"
                    color:              "white"
                    font.bold:          true
                }

                MouseArea {
                    id:                 followCloseArea
                    anchors.fill:       parent
                    anchors.margins:    -ScreenTools.defaultFontPixelHeight * 0.4
                    preventStealing:    true
                    onClicked: {
                        targetTracker.stop()
                        followMessage.show(qsTr("AI follow stopped"))
                    }
                }
            }

            QGCLabel {
                anchors.bottom:     parent.top
                anchors.left:       parent.left
                text:               targetTracker.lost ? qsTr("Searching") : qsTr("Following")
                color:              "white"
                font.bold:          true
                style:              Text.Outline
                styleColor:         "black"
            }
        }
    }

    QGCLabel {
        anchors.horizontalCenter:   parent.horizontalCenter
        anchors.top:                parent.top
        anchors.topMargin:          ScreenTools.defaultFontPixelHeight * 4.5
        visible:                    _aiFollowOffered && !targetTracker.active && !followMessage.visible
        text:                       targetTracker.detections.length > 0 ? qsTr("AI follow: touch a boxed object, or drag a box round the target")
                                                                         : qsTr("AI follow: drag a box round the target")
        color:                      "white"
        style:                      Text.Outline
        styleColor:                 "black"
    }

    QGCLabel {
        id:                         followMessage
        anchors.horizontalCenter:   parent.horizontalCenter
        anchors.top:                parent.top
        anchors.topMargin:          ScreenTools.defaultFontPixelHeight * 4.5
        visible:                    false
        color:                      "white"
        font.bold:                  true
        style:                      Text.Outline
        styleColor:                 "black"

        function show(message) {
            text = message
            visible = true
            followMessageTimer.restart()
        }

        Timer {
            id:             followMessageTimer
            interval:       4000
            onTriggered:    followMessage.visible = false
        }
    }

    ProximityRadarVideoView{
        anchors.fill:   parent
        vehicle:        QGroundControl.multiVehicleManager.activeVehicle
    }

    ObstacleDistanceOverlayVideo {
        id: obstacleDistance
        showText: pipState.state === pipState.fullState
    }
}
