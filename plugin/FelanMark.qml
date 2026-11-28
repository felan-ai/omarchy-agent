import QtQuick
import QtQuick.Shapes

// Felan's aperture mark in one color, drawn as vectors so it takes the bar's
// and the theme's colors at any size. Artwork box: 224 x 234.
Item {
  id: root

  property real size: 16
  property color color: "white"

  implicitWidth: size * 224 / 234
  implicitHeight: size

  Shape {
    width: 224
    height: 234
    scale: root.size / 234
    transformOrigin: Item.TopLeft
    preferredRendererType: Shape.CurveRenderer

    ShapePath {
      fillColor: root.color
      strokeWidth: -1
      PathSvg { path: "M99.6 6.1C91.9 7.2 80.5 10.4 72.8 13.5C66.8 15.9 51.4 24.5 50.6 25.9C50.3 26.3 51.9 28.8 54.1 31.5C59.7 38.5 62.5 48.1 61.6 57.1L61 64L67.2 58.9C80.3 48.3 95.4 42.9 112.5 42.7C124.4 42.6 132.1 44.4 143.5 49.9C181.3 68.2 195.1 114.4 173.8 151.2C166.3 164.2 152.9 175.9 139.1 181.5C98 198.2 50.8 172.3 42.4 128.4C39.8 114.7 41.2 98.6 46 87.4C47.1 84.9 48 82.7 48 82.5C48 82.4 45.2 83.4 41.8 84.8C34 88.1 22.1 88.4 15 85.6C12.5 84.7 9.9 83.8 9.1 83.7C5.5 83.2 2.3 108.9 3.9 124.7C12.3 206.7 105.5 251.8 173.4 206.6C206.3 184.7 225.2 144.3 221 104.9C216.2 59.9 188.7 24 148.7 10.5C134.2 5.7 114.7 3.9 99.6 6.1Z" }
    }
    ShapePath {
      fillColor: root.color
      strokeWidth: -1
      PathSvg { path: "M16.5 30.4C7.6 34.5 3 41.9 3 51.7C3.1 69.8 22.7 80.7 38 71.2C49.9 63.8 52.4 46.8 43.2 35.8C39.7 31.7 31.6 28 26 28C23.4 28 19.4 29 16.5 30.4Z" }
    }
    ShapePath {
      fillColor: root.color
      strokeWidth: -1
      PathSvg { path: "M104 85.9C95.7 88.4 88.4 95.7 85 104.6C77.8 123.8 92.1 144.2 112.9 144.2C144.1 144.2 153.2 100.7 124.7 87.4C119.3 84.9 109.6 84.2 104 85.9Z" }
    }
  }
}
