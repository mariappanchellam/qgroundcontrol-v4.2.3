/****************************************************************************
 *
 * DhakshaGroundControl: AI follow. Keeps a target the operator boxed on the video in the
 * middle of the picture by turning the gimbal.
 *
 ****************************************************************************/

#include "DhakshaTargetTracker.h"
#include "DhakshaCameraManager.h"
#include "DhakshaGimbalCamera.h"

#include <QImage>
#include <QtMath>

DhakshaTargetTracker::DhakshaTargetTracker(QObject* parent)
    : QObject(parent)
{
    _timer.setInterval(_intervalMSecs);
    connect(&_timer, &QTimer::timeout, this, &DhakshaTargetTracker::_grab);
    connect(DhakshaCameraManager::instance(), &DhakshaCameraManager::aiFollowStopRequested, this, &DhakshaTargetTracker::stop);
    connect(DhakshaCameraManager::instance(), &DhakshaCameraManager::cameraChanged,         this, &DhakshaTargetTracker::stop);
}

DhakshaTargetTracker::~DhakshaTargetTracker()
{
    stop();
}

void DhakshaTargetTracker::setSource(QQuickItem* source)
{
    if (source != _source) {
        stop();
        _source = source;
        emit sourceChanged();
    }
}

void DhakshaTargetTracker::start(qreal x, qreal y, qreal width, qreal height)
{
    if (!_source || !DhakshaCameraManager::instance()->camera()) {
        return;
    }
    stop();
    _pendingTarget = QRectF(x, y, width, height).intersected(QRectF(0, 0, 1, 1));
    if (_pendingTarget.isEmpty()) {
        return;
    }
    _target = _pendingTarget;
    emit targetChanged();
    _active = true;
    emit activeChanged();
    DhakshaCameraManager::instance()->setAiFollowActive(true);
    _timer.start();
    _grab();
}

void DhakshaTargetTracker::stop()
{
    if (!_active) {
        return;
    }
    _timer.stop();
    _grabResult.reset();
    _core.clear();
    _pendingTarget = QRectF();
    _stopGimbal();
    _setLost(false);
    _active = false;
    emit activeChanged();
    DhakshaCameraManager::instance()->setAiFollowActive(false);
}

void DhakshaTargetTracker::_grab()
{
    // One picture at a time: a slow device skips pictures instead of queueing them
    if (!_active || _grabResult) {
        return;
    }
    if (!_source || !_source->isVisible() || _source->width() < 1 || _source->height() < 1) {
        stop();
        return;
    }
    const int height = qMax(2, qRound(_pictureWidth * _source->height() / _source->width()));
    _grabResult = _source->grabToImage(QSize(_pictureWidth, height));
    if (_grabResult) {
        connect(_grabResult.data(), &QQuickItemGrabResult::ready, this, &DhakshaTargetTracker::_frameReady);
    }
}

void DhakshaTargetTracker::_frameReady()
{
    if (!_grabResult) {
        return;
    }
    const QImage grey = _grabResult->image().convertToFormat(QImage::Format_Grayscale8);
    _grabResult.reset();
    if (!_active || grey.isNull()) {
        return;
    }
    const int width  = grey.width();
    const int height = grey.height();

    if (!_pendingTarget.isEmpty()) {
        const QRectF box = _pendingTarget;
        _pendingTarget = QRectF();
        const bool picked = _core.setTarget(grey.constBits(), width, height, grey.bytesPerLine(),
                                            qRound(box.x() * width), qRound(box.y() * height),
                                            qRound(box.width() * width), qRound(box.height() * height));
        if (!picked) {
            emit message(tr("Nothing to follow in that box. Box a larger area with some detail."));
            stop();
            return;
        }
        if (DhakshaGimbalCamera* camera = DhakshaCameraManager::instance()->camera()) {
            camera->autoFocus();
        }
        qInfo() << "AI follow: target picked" << box;
        return;
    }

    const DhakshaTrackerCore::Result result = _core.update(grey.constBits(), width, height, grey.bytesPerLine());
    if (result.found) {
        _setLost(false);
        _target = QRectF(result.x / width, result.y / height, result.width / width, result.height / height);
        emit targetChanged();
        _steer(result, width, height);
        return;
    }

    if (!_lost) {
        _setLost(true);
        _lostTime.start();
    }
    if (_lostTime.elapsed() > _holdMSecs) {
        _stopGimbal();
    }
    if (_lostTime.elapsed() > _giveUpMSecs) {
        qInfo() << "AI follow: target lost";
        emit message(tr("Target lost. Box it again to follow."));
        stop();
    }
}

void DhakshaTargetTracker::_steer(const DhakshaTrackerCore::Result& result, int width, int height)
{
    DhakshaGimbalCamera* camera = DhakshaCameraManager::instance()->camera();
    if (!camera) {
        stop();
        return;
    }
    // Offset of the target's middle from the picture's middle: -1 left or bottom edge, +1 right or top edge
    const double offsetX = (result.x + result.width  / 2) / width  * 2 - 1;
    const double offsetY = 1 - (result.y + result.height / 2) / height * 2;

    // Same scale as the on-screen joystick: 100 is the speed set under the camera settings
    const double limit = DhakshaCameraManager::instance()->gimbalMaxSpeed() / 60.0;
    auto speed = [limit](double offset) {
        if (qAbs(offset) < _deadZone) {
            return 0;
        }
        const double percent = qBound(-100.0, offset * _gain * 100, 100.0) * limit;
        // Small speeds are below what the gimbals answer to
        return static_cast<int>(percent > 0 ? qMax(3.0, percent) : qMin(-3.0, percent));
    };
    const int yaw   = speed(offsetX);
    const int pitch = speed(offsetY);

    if (yaw == 0 && pitch == 0) {
        _stopGimbal();
    } else if (!_gimbalMoving || yaw != _yawSent || pitch != _pitchSent) {
        camera->gimbalSpeed(yaw, pitch);
        _gimbalMoving = true;
        _yawSent = yaw;
        _pitchSent = pitch;
    }
}

void DhakshaTargetTracker::_stopGimbal()
{
    if (_gimbalMoving) {
        _gimbalMoving = false;
        _yawSent = 0;
        _pitchSent = 0;
        if (DhakshaGimbalCamera* camera = DhakshaCameraManager::instance()->camera()) {
            camera->gimbalStop();
        }
    }
}

void DhakshaTargetTracker::_setLost(bool lost)
{
    if (lost != _lost) {
        _lost = lost;
        emit lostChanged();
    }
}
