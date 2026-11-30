require "open3"
require "tmpdir"

class Receipt::TextExtractor
  MAX_TEXT_LENGTH = 20_000

  def self.call(receipt)
    bytes = receipt.file.download
    Dir.mktmpdir("receipt-ocr-") do |directory|
      if receipt.file.blob.content_type == "application/pdf"
        pdf_text(bytes, directory)
      else
        image_text(bytes, directory, content_type: receipt.file.blob.content_type)
      end
    end.to_s.first(MAX_TEXT_LENGTH)
  end

  # A narrow second pass can separate the small printed GST amount from a
  # nearby large total when full-page Vision OCR merges those figures.
  def self.totals_text(receipt)
    return unless receipt.file.blob.image? && ENV["VISION_OCR_TOKEN"].present?

    bytes = receipt.file.download
    image = Vips::Image.new_from_buffer(bytes, "").autorot
    top = (image.height * 0.5).floor
    height = [ (image.height * 0.3).ceil, image.height - top ].min
    return if height < 1

    Dir.mktmpdir("receipt-totals-ocr-") do |directory|
      crop = image.crop(0, top, image.width, height)
      crop = crop.resize(2400.0 / crop.width) if crop.width > 2400
      path = File.join(directory, "totals.png")
      crop.write_to_file(path)
      Receipt::LocalVision.call(path, content_type: "image/png")
    end
  rescue StandardError => error
    Rails.logger.warn("Receipt totals OCR unavailable: #{error.class.name}")
    nil
  end

  def self.pdf_text(bytes, directory)
    text = begin
      Pdf::TextExtractor.pages(bytes, max_pages: 2).join("\n")
    rescue StandardError
      ""
    end
    return text if text.strip.length >= 30

    path = File.join(directory, "receipt.pdf")
    File.binwrite(path, bytes)
    output_prefix = File.join(directory, "page")
    run!("pdftoppm", "-f", "1", "-singlefile", "-scale-to", "2000", "-png", path, output_prefix)
    ocr(File.join(directory, "page.png"))
  end

  def self.image_text(bytes, directory, content_type:)
    extension = { "image/jpeg" => ".jpg", "image/png" => ".png", "image/gif" => ".gif", "image/webp" => ".webp" }.fetch(content_type)
    original_path = File.join(directory, "receipt-original#{extension}")
    File.binwrite(original_path, bytes)
    vision_text = Receipt::LocalVision.call(original_path, content_type:)
    return vision_text if vision_text.present?

    path = File.join(directory, "receipt.png")
    Vips::Image.thumbnail_buffer(bytes, 2000).write_to_file(path)
    tesseract(path)
  end

  def self.ocr(path)
    vision_text = Receipt::LocalVision.call(path, content_type: "image/png")
    return vision_text if vision_text.present?

    tesseract(path)
  end

  def self.tesseract(path)
    run!("tesseract", path, "stdout", "-l", "eng")
  end

  def self.run!(*arguments)
    output, error, status = Open3.capture3("timeout", "25", *arguments)
    raise "Receipt extraction command failed: #{arguments.first}" unless status.success?

    output
  end
  private_class_method :pdf_text, :image_text, :ocr, :tesseract, :run!
end
