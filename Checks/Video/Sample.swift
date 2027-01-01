// Generated desktop. No screen, file, microphone or user content.
import AVFoundation
import CoreText
import Foundation

enum ReadingSample {
    static let width = 1536, height = 960
    static let values = [
        "Москва", "Тверь", "Казань", "Иркутск", "Ярославль", "Суздаль", "Псков", "Выборг",
        "Самара", "Омск", "Тула", "Воронеж", "Ижевск", "Пермь", "Томск", "Калуга",
        "Коломна", "Вологда", "Мурманск", "Рязань", "Владимир", "Ростов", "Сочи", "Уфа",
        "Киров", "Архангельск", "Дмитров", "Орёл", "Кострома", "Петрозаводск", "Смоленск"
    ]
    static func image(offset: Int = 0, gray: Bool = false, light:Bool = false, pointer: Int? = nil) -> CVPixelBuffer {
        let w = width, h = height
        let image = surface(w,h,kCVPixelFormatType_32BGRA)
        CVPixelBufferLockBaseAddress(image,[])
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let c = CGContext(data:CVPixelBufferGetBaseAddress(image), width:w, height:h,bitsPerComponent:8,
                          bytesPerRow:CVPixelBufferGetBytesPerRow(image),space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info)!
        func color(_ n:Int) -> CGColor {
            CGColor(red:CGFloat(n>>16)/255, green:CGFloat((n>>8)&255)/255,blue:CGFloat(n&255)/255,alpha:1)
        }
        func box(_ x:Int,_ y:Int,_ width:Int,_ height:Int,_ n:Int) {
            c.setFillColor(color(n))
            c.fill(CGRect(x:x,y:h-y-height,width:width,height:height))
        }
        func line(_ value:String,_ x:Int,_ y:Int,_ size:CGFloat=15,_ n:Int=0xe6e9ed,_ bold:Bool=false) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold":"HelveticaNeue") as CFString,size,nil)
            let attributes:[NSAttributedString.Key:Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String):font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):color(n)]
            let label = CTLineCreateWithAttributedString(NSAttributedString(string:value,attributes:attributes))
            c.textPosition = CGPoint(x:x,y:h-y)
            CTLineDraw(label,c)
        }
        let gradient=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),
            colors:[color(0x232365),color(0x5032ac),color(0x1862ab)] as CFArray, locations:nil)!
        c.drawLinearGradient(gradient,start:.zero,end:CGPoint(x:w,y:h),options:[])
        box(0,0,w,32,0x151849)
        line("SkyPort     Файл       Правка       Вид       Окно       Справка",44,22,15)
        line("17:35",1450,22,15)
        box(88,76,1360,813,0x1d2128)
        box(88,76,1360,56,0x30353e)
        for (i,k) in [0xf26a5e,0xf5bd4e,0x5dca51].enumerated() {
            c.setFillColor(color(k)); c.fillEllipse(in: CGRect(x:108+i*22,y:h-110,width:13,height:13))
        }
        line("Проекты   /   Маршруты",376,111,19,0xf2f5fa,true)
        line("Поиск по папке",1230,110,15,0xa9bbc8)
        box(88,132,243,757,0x262b35)
        line("Избранное",116,168,13,0x9caabc,true)
        box(100,228,217,34,0x3364a2)
        for (i,label) in ["Недавние","Проекты","Документы","Рабочий стол","Загрузки","Музыка","Фотографии","Домой"].enumerated() {
            box(117,195+i*44,18,14,0x63acfa)
            line(label,150,209+i*44,16)
        }
        for (i,title) in ["Название","Дата изменения","Код","Размер","Формат"].enumerated() {
            line(title,[406,706,910,1084,1247][i],166,14,0xb5bdc8,true)
        }
        for i in 0..<24 {
            let j = (i+offset)%values.count, y = 201+28*i
            if i%2 == 0 { box(344,y-19,1090,28,0x252a32) }
            box(379,y-11,15,13,0x44a9fa)
            box(379,y-14,7,5,0x8bcfff)
            line(values[j]+"   —   маршрут "+String(101+j),406,y,15)
            line(String(format:"%02d.12.2026    %02d:%02d",j+1,9+j%12,j*7%60),706,y,14)
            line(String(format:"MK-%05d",37259+j*113),910,y,15)
            line(String(format:"%d МБ",32+j*13),1084,y,14)
            line(j%3==0 ? "Архив ZIP" : "Папка",1247,y,14,0xc0c7d1)
        }
        if let pointer {
            let x = 686 + (pointer % 6)*29
            box(x,452,2,22,0x151515)
            for i in 0..<18 {
                box(x+1,452+i,1+i*3/4,1,0xffffff)
                if i > 2 { box(x+2,452+i,max(1,i*3/4-2),1,0x111111) }
            }
        }
        CVPixelBufferUnlockBaseAddress(image,[])
        let result = resized(image,w,h)
        if light {
            CVPixelBufferLockBaseAddress(result,[])
            let base = CVPixelBufferGetBaseAddressOfPlane(result,0)!.assumingMemoryBound(to:UInt8.self)
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(result,0)
            for y in 0..<h {
                for x in 0..<w { base[y*pitch+x] = 251 &- base[y*pitch+x] }
            }
            CVPixelBufferUnlockBaseAddress(result,[])
        }
        if gray {
            CVPixelBufferLockBaseAddress(result,[])
            memset(CVPixelBufferGetBaseAddressOfPlane(result,1)!,128,
                   CVPixelBufferGetBytesPerRowOfPlane(result,1)*CVPixelBufferGetHeightOfPlane(result,1))
            CVPixelBufferUnlockBaseAddress(result,[])
        }
        return result
    }
    static func surface(_ w:Int,_ h:Int,_ format:OSType) -> CVPixelBuffer {
        var buffer:CVPixelBuffer?
        let attrs:[CFString:Any]=[kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]]
        precondition(CVPixelBufferCreate(nil,w,h,format,attrs as CFDictionary,&buffer) == 0)
        return buffer!
    }
    static func resized(_ src:CVPixelBuffer,_ w:Int,_ h:Int) -> CVPixelBuffer {
        var session:VTPixelTransferSession?
        precondition(VTPixelTransferSessionCreate(allocator:nil,pixelTransferSessionOut:&session)==noErr)
        let result = surface(w,h,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        precondition(VTPixelTransferSessionTransferImage(session!,from:src,to:result)==noErr)
        VTPixelTransferSessionInvalidate(session!)
        return result
    }
}
